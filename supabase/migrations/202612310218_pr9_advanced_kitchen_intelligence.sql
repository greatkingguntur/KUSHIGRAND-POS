-- PR9 Advanced Kitchen Intelligence: priority, prep timing, delay alerts and reporting.
begin;

alter table public.kitchen_tickets
  add column if not exists priority smallint not null default 3
    check (priority between 1 and 5),
  add column if not exists estimated_ready_at timestamptz,
  add column if not exists promised_at timestamptz,
  add column if not exists delay_alerted_at timestamptz;

alter table public.restaurant_order_items
  add column if not exists prep_started_at timestamptz,
  add column if not exists ready_at timestamptz,
  add column if not exists prep_duration_seconds integer
    generated always as (
      case when prep_started_at is not null and ready_at is not null
        then greatest(0,extract(epoch from (ready_at-prep_started_at))::integer)
        else null end
    ) stored;

create index if not exists kitchen_tickets_priority_queue_idx
  on public.kitchen_tickets(restaurant_id,status,priority,received_at)
  where status in ('new','accepted','preparing');

create table if not exists public.kitchen_item_events (
  id uuid primary key default gen_random_uuid(),
  restaurant_id uuid not null references public.restaurants(id) on delete restrict,
  order_id uuid not null,
  order_item_id uuid not null,
  event_type text not null check(event_type in ('started','ready','cancelled','priority_changed','estimate_changed')),
  previous_value text,
  new_value text,
  actor_user_id uuid references auth.users(id) on delete set null,
  occurred_at timestamptz not null default now(),
  foreign key(restaurant_id,order_id) references public.restaurant_orders(restaurant_id,id) on delete cascade,
  foreign key(restaurant_id,order_item_id) references public.restaurant_order_items(restaurant_id,id) on delete cascade
);
create index if not exists kitchen_item_events_reporting_idx
  on public.kitchen_item_events(restaurant_id,occurred_at desc,event_type);

alter table public.kitchen_item_events enable row level security;
revoke all on public.kitchen_item_events from public,anon;
grant select on public.kitchen_item_events to authenticated;
revoke insert,update,delete,truncate,references,trigger on public.kitchen_item_events from authenticated;
drop policy if exists pr9_kitchen_events_read_members on public.kitchen_item_events;
create policy pr9_kitchen_events_read_members on public.kitchen_item_events
 for select to authenticated using(public.is_restaurant_member(restaurant_id));

create or replace function public.set_kitchen_ticket_priority(
 p_restaurant_id uuid,p_ticket_id uuid,p_priority smallint
) returns void language plpgsql security definer set search_path='' as $$
declare v_old smallint; v_order uuid; v_user uuid:=auth.uid();
begin
 if v_user is null then raise exception 'Authentication required' using errcode='28000'; end if;
 if not public.has_restaurant_role(p_restaurant_id,array['owner','manager','kitchen','server','cashier']) then
  raise exception 'Kitchen access required' using errcode='42501';
 end if;
 if p_priority is null or p_priority not between 1 and 5 then
  raise exception 'Priority must be between 1 and 5' using errcode='22023';
 end if;
 select priority,order_id into v_old,v_order from public.kitchen_tickets
  where id=p_ticket_id and restaurant_id=p_restaurant_id and status in ('new','accepted','preparing')
  for update;
 if not found then raise exception 'Active kitchen ticket not found' using errcode='P0002'; end if;
 update public.kitchen_tickets set priority=p_priority,updated_at=now()
  where id=p_ticket_id and restaurant_id=p_restaurant_id;
 insert into public.kitchen_item_events(restaurant_id,order_id,order_item_id,event_type,previous_value,new_value,actor_user_id)
 select p_restaurant_id,v_order,oi.id,'priority_changed',v_old::text,p_priority::text,v_user
 from public.restaurant_order_items oi where oi.restaurant_id=p_restaurant_id and oi.order_id=v_order;
end $$;

create or replace function public.set_kitchen_ticket_estimate(
 p_restaurant_id uuid,p_ticket_id uuid,p_minutes integer
) returns timestamptz language plpgsql security definer set search_path='' as $$
declare v_order uuid;v_estimate timestamptz;v_old timestamptz;v_user uuid:=auth.uid();
begin
 if v_user is null then raise exception 'Authentication required' using errcode='28000'; end if;
 if not public.has_restaurant_role(p_restaurant_id,array['owner','manager','kitchen']) then
  raise exception 'Kitchen estimate access required' using errcode='42501';
 end if;
 if p_minutes is null or p_minutes not between 1 and 360 then
  raise exception 'Preparation estimate must be 1–360 minutes' using errcode='22023';
 end if;
 select order_id,estimated_ready_at into v_order,v_old from public.kitchen_tickets
  where id=p_ticket_id and restaurant_id=p_restaurant_id and status in ('new','accepted','preparing')
  for update;
 if not found then raise exception 'Active kitchen ticket not found' using errcode='P0002'; end if;
 v_estimate:=now()+make_interval(mins=>p_minutes);
 update public.kitchen_tickets set estimated_ready_at=v_estimate,updated_at=now()
  where id=p_ticket_id and restaurant_id=p_restaurant_id;
 insert into public.kitchen_item_events(restaurant_id,order_id,order_item_id,event_type,previous_value,new_value,actor_user_id)
 select p_restaurant_id,v_order,oi.id,'estimate_changed',v_old::text,v_estimate::text,v_user
 from public.restaurant_order_items oi where oi.restaurant_id=p_restaurant_id and oi.order_id=v_order;
 return v_estimate;
end $$;

-- Replace the existing transition RPC to persist accurate per-item prep durations
-- while retaining its established role checks and aggregate ticket/order semantics.
create or replace function public.update_kitchen_item_status(
 p_restaurant_id uuid,p_order_item_id uuid,p_status text
) returns void language plpgsql security definer set search_path='' as $$
declare v_order_id uuid;v_ticket_id uuid;v_statuses text[];v_current text;v_user uuid:=auth.uid();
begin
 if v_user is null then raise exception 'Authentication required' using errcode='28000'; end if;
 if not public.has_restaurant_role(p_restaurant_id,array['owner','manager','kitchen']) then
  raise exception 'Kitchen access required' using errcode='42501';
 end if;
 if p_status not in ('preparing','ready','cancelled') then
  raise exception 'Unsupported kitchen status' using errcode='22023';
 end if;
 select order_id,status into v_order_id,v_current from public.restaurant_order_items
  where id=p_order_item_id and restaurant_id=p_restaurant_id for update;
 if not found then raise exception 'Order item not found' using errcode='P0002'; end if;
 if not ((v_current='pending' and p_status in ('preparing','cancelled')) or
         (v_current='preparing' and p_status in ('ready','cancelled'))) then
  raise exception 'Invalid kitchen item status transition' using errcode='55000';
 end if;
 update public.restaurant_order_items set status=p_status,
  prep_started_at=case when p_status='preparing' then coalesce(prep_started_at,now()) else prep_started_at end,
  ready_at=case when p_status='ready' then now() else ready_at end,
  updated_at=now()
 where id=p_order_item_id and restaurant_id=p_restaurant_id;
 insert into public.kitchen_item_events(restaurant_id,order_id,order_item_id,event_type,previous_value,new_value,actor_user_id)
 values(p_restaurant_id,v_order_id,p_order_item_id,
  case p_status when 'preparing' then 'started' when 'ready' then 'ready' else 'cancelled' end,
  v_current,p_status,v_user);
 select id into v_ticket_id from public.kitchen_tickets
  where restaurant_id=p_restaurant_id and order_id=v_order_id for update;
 if v_ticket_id is null then raise exception 'Kitchen ticket not found' using errcode='P0002'; end if;
 select array_agg(status) into v_statuses from public.restaurant_order_items
  where restaurant_id=p_restaurant_id and order_id=v_order_id;
 if v_statuses is not null and array_length(v_statuses,1)>0
  and array_position(v_statuses,'cancelled') is not null
  and array_length(v_statuses,1)=(select count(*) from public.restaurant_order_items
   where restaurant_id=p_restaurant_id and order_id=v_order_id and status='cancelled') then
  update public.kitchen_tickets set status='cancelled',updated_at=now() where id=v_ticket_id;
  update public.restaurant_orders set status='cancelled',updated_at=now()
   where id=v_order_id and status not in ('voided','completed');
 elsif v_statuses is not null and not ('pending'=any(v_statuses)) and not ('preparing'=any(v_statuses)) then
  update public.kitchen_tickets set status='ready',ready_at=coalesce(ready_at,now()),updated_at=now()
   where id=v_ticket_id;
  update public.restaurant_orders set status='ready',updated_at=now()
   where id=v_order_id and status not in ('cancelled','voided','completed');
 elsif 'preparing'=any(v_statuses) or 'ready'=any(v_statuses) then
  update public.kitchen_tickets set status='preparing',started_at=coalesce(started_at,now()),updated_at=now()
   where id=v_ticket_id;
  update public.restaurant_orders set status='preparing',updated_at=now()
   where id=v_order_id and status not in ('cancelled','voided','completed');
 end if;
end $$;

create or replace view public.kitchen_performance_daily with (security_invoker=true) as
select e.restaurant_id,(e.occurred_at at time zone 'UTC')::date as report_date,
 count(*) filter(where e.event_type='started') as items_started,
 count(*) filter(where e.event_type='ready') as items_completed,
 round(avg(oi.prep_duration_seconds) filter(where e.event_type='ready' and oi.prep_duration_seconds is not null))::integer as avg_prep_seconds,
 count(distinct e.order_id) filter(where e.event_type='ready') as orders_touched
from public.kitchen_item_events e
join public.restaurant_order_items oi on oi.restaurant_id=e.restaurant_id and oi.id=e.order_item_id
group by e.restaurant_id,(e.occurred_at at time zone 'UTC')::date;
grant select on public.kitchen_performance_daily to authenticated;

revoke all on function public.set_kitchen_ticket_priority(uuid,uuid,smallint) from public,anon;
revoke all on function public.set_kitchen_ticket_estimate(uuid,uuid,integer) from public,anon;
revoke all on function public.update_kitchen_item_status(uuid,uuid,text) from public,anon;
grant execute on function public.set_kitchen_ticket_priority(uuid,uuid,smallint) to authenticated;
grant execute on function public.set_kitchen_ticket_estimate(uuid,uuid,integer) to authenticated;
grant execute on function public.update_kitchen_item_status(uuid,uuid,text) to authenticated;

commit;
notify pgrst,'reload schema';
