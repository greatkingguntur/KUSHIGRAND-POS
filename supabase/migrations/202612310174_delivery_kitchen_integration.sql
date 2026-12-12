-- DM-PR2: atomic delivery acceptance into POS + one idempotent KOT.
begin;

alter table public.delivery_orders
  add column if not exists priority text not null default 'normal'
    check(priority in ('low','normal','high','urgent')),
  add column if not exists accepted_at timestamptz,
  add column if not exists rejected_at timestamptz,
  add column if not exists rejection_reason text,
  add column if not exists preparation_started_at timestamptz,
  add column if not exists ready_at timestamptz,
  add column if not exists preparation_minutes integer,
  add column if not exists cancellation_reason text;

create unique index if not exists delivery_orders_pos_order_uidx
  on public.delivery_orders(restaurant_id,restaurant_order_id)
  where restaurant_order_id is not null;

create table if not exists public.delivery_order_handoffs (
  id uuid primary key default gen_random_uuid(),
  restaurant_id uuid not null references public.restaurants(id) on delete restrict,
  delivery_order_id uuid not null,
  restaurant_order_id uuid not null,
  kitchen_ticket_id uuid not null,
  handoff_status text not null default 'completed' check(handoff_status in ('completed')),
  created_at timestamptz not null default now(),
  unique(restaurant_id,delivery_order_id),
  unique(restaurant_id,restaurant_order_id),
  unique(restaurant_id,kitchen_ticket_id),
  foreign key(restaurant_id,delivery_order_id) references public.delivery_orders(restaurant_id,id) on delete restrict,
  foreign key(restaurant_id,restaurant_order_id) references public.restaurant_orders(restaurant_id,id) on delete restrict,
  foreign key(restaurant_id,kitchen_ticket_id) references public.kitchen_tickets(restaurant_id,id) on delete restrict
);
alter table public.delivery_order_handoffs enable row level security;
revoke all on public.delivery_order_handoffs from anon,authenticated;
grant select on public.delivery_order_handoffs to authenticated;
create policy delivery_handoffs_read_members on public.delivery_order_handoffs
 for select to authenticated using(public.is_restaurant_member(restaurant_id));

create or replace function public.accept_delivery_order(
 p_restaurant_id uuid,p_delivery_order_id uuid,p_priority text default 'normal'
) returns uuid
language plpgsql security definer set search_path='' as $$
declare
 v_user uuid:=auth.uid();
 v_delivery public.delivery_orders%rowtype;
 v_existing uuid;
 v_pos uuid;
 v_ticket uuid;
 v_order_number text;
 v_item_count integer;
 v_item record;
begin
 if v_user is null or not public.has_restaurant_role(p_restaurant_id,array['owner','manager','server','cashier']) then
  raise exception 'delivery_access_denied' using errcode='42501';
 end if;
 if p_priority not in ('low','normal','high','urgent') then
  raise exception 'invalid_delivery_priority' using errcode='22023';
 end if;
 select * into v_delivery from public.delivery_orders
  where id=p_delivery_order_id and restaurant_id=p_restaurant_id for update;
 if not found then raise exception 'delivery_order_not_found' using errcode='P0002'; end if;
 select restaurant_order_id into v_existing from public.delivery_order_handoffs
  where restaurant_id=p_restaurant_id and delivery_order_id=p_delivery_order_id;
 if v_existing is not null then return v_existing; end if;
 if v_delivery.status<>'pending' then raise exception 'delivery_order_not_pending' using errcode='55000'; end if;
 select count(*) into v_item_count from public.delivery_order_items
  where restaurant_id=p_restaurant_id and delivery_order_id=p_delivery_order_id;
 if v_item_count<1 or v_item_count>100 then raise exception 'invalid_delivery_order_items' using errcode='22023'; end if;

 v_order_number:='delivery:'||p_delivery_order_id::text;
 insert into public.restaurant_orders(
  restaurant_id,table_id,source,status,order_type,guest_count,customer_name,customer_phone,notes,
  subtotal_paise,discount_paise,service_charge_paise,tax_paise,total_paise,tax_mode,tax_rate,
  created_by,submitted_at,sync_source_id,source_order_number
 ) values(
  p_restaurant_id,null,'delivery','submitted','delivery',1,v_delivery.customer_name,v_delivery.customer_phone,
  coalesce(v_delivery.delivery_instructions,''),
  v_delivery.subtotal_paise,v_delivery.discount_paise,v_delivery.delivery_fee_paise,v_delivery.tax_paise,
  v_delivery.total_paise,'none',0,v_user,now(),v_order_number,v_delivery.order_number::text
 ) on conflict(restaurant_id,sync_source_id) where sync_source_id is not null do nothing
 returning id into v_pos;
 if v_pos is null then
  select id into v_pos from public.restaurant_orders where restaurant_id=p_restaurant_id and sync_source_id=v_order_number;
 end if;
 if v_pos is null then raise exception 'delivery_pos_order_creation_failed' using errcode='23503'; end if;

 for v_item in select * from public.delivery_order_items
  where restaurant_id=p_restaurant_id and delivery_order_id=p_delivery_order_id order by created_at,id
 loop
  insert into public.restaurant_order_items(
   restaurant_id,order_id,menu_item_id,item_name,quantity,unit_price_paise,options,special_instructions,sync_source_id
  ) values(
   p_restaurant_id,v_pos,v_item.menu_item_id,v_item.item_name,v_item.quantity,v_item.unit_price_paise,
   '[]'::jsonb,v_item.notes,'delivery:'||p_delivery_order_id::text||':item:'||v_item.id::text
  ) on conflict(restaurant_id,sync_source_id) where sync_source_id is not null do nothing;
 end loop;

 insert into public.kitchen_tickets(restaurant_id,order_id,status,station,sync_source_id)
 values(p_restaurant_id,v_pos,'new','Main','delivery:'||p_delivery_order_id::text||':kot')
 on conflict(restaurant_id,sync_source_id) where sync_source_id is not null do nothing
 returning id into v_ticket;
 if v_ticket is null then
  select id into v_ticket from public.kitchen_tickets where restaurant_id=p_restaurant_id
   and sync_source_id='delivery:'||p_delivery_order_id::text||':kot';
 end if;
 if v_ticket is null then raise exception 'delivery_kot_creation_failed' using errcode='23503'; end if;

 insert into public.kitchen_ticket_items(restaurant_id,sync_source_id,kitchen_ticket_id,order_item_id,quantity,status,kitchen_note)
 select p_restaurant_id,'delivery:'||p_delivery_order_id::text||':kot-item:'||oi.id::text,
  v_ticket,oi.id,oi.quantity,'queued',oi.special_instructions
 from public.restaurant_order_items oi
 where oi.restaurant_id=p_restaurant_id and oi.order_id=v_pos
 on conflict(restaurant_id,sync_source_id) do nothing;

 insert into public.delivery_order_handoffs(restaurant_id,delivery_order_id,restaurant_order_id,kitchen_ticket_id)
 values(p_restaurant_id,p_delivery_order_id,v_pos,v_ticket)
 on conflict(restaurant_id,delivery_order_id) do nothing;

 update public.delivery_orders set status='confirmed',restaurant_order_id=v_pos,
  priority=p_priority,accepted_at=now(),updated_at=now()
 where id=p_delivery_order_id and restaurant_id=p_restaurant_id;
 return v_pos;
end $$;

create or replace function public.reject_delivery_order(
 p_restaurant_id uuid,p_delivery_order_id uuid,p_reason text
) returns boolean language plpgsql security definer set search_path='' as $$
declare v_order public.delivery_orders%rowtype;
begin
 if auth.uid() is null or not public.has_restaurant_role(p_restaurant_id,array['owner','manager','server','cashier']) then
  raise exception 'delivery_access_denied' using errcode='42501';
 end if;
 if nullif(trim(coalesce(p_reason,'')),'') is null or char_length(trim(p_reason))>500 then
  raise exception 'delivery_rejection_reason_required' using errcode='22023';
 end if;
 select * into v_order from public.delivery_orders
  where id=p_delivery_order_id and restaurant_id=p_restaurant_id for update;
 if not found then raise exception 'delivery_order_not_found' using errcode='P0002'; end if;
 if v_order.status<>'pending' then raise exception 'delivery_order_not_pending' using errcode='55000'; end if;
 update public.delivery_orders set status='cancelled',rejected_at=now(),
  rejection_reason=trim(p_reason),cancellation_reason=trim(p_reason),updated_at=now()
 where id=p_delivery_order_id and restaurant_id=p_restaurant_id;
 return true;
end $$;

create or replace function public.cancel_delivery_order(
 p_restaurant_id uuid,p_delivery_order_id uuid,p_reason text
) returns boolean language plpgsql security definer set search_path='' as $$
declare v_order public.delivery_orders%rowtype;
begin
 if auth.uid() is null or not public.has_restaurant_role(p_restaurant_id,array['owner','manager','server','cashier']) then
  raise exception 'delivery_access_denied' using errcode='42501';
 end if;
 if nullif(trim(coalesce(p_reason,'')),'') is null or char_length(trim(p_reason))>500 then
  raise exception 'delivery_cancellation_reason_required' using errcode='22023';
 end if;
 select * into v_order from public.delivery_orders
  where id=p_delivery_order_id and restaurant_id=p_restaurant_id for update;
 if not found then raise exception 'delivery_order_not_found' using errcode='P0002'; end if;
 if v_order.status not in ('confirmed','preparing','ready','assigned') then
  raise exception 'delivery_order_cannot_be_cancelled' using errcode='55000';
 end if;
 update public.delivery_orders set status='cancelled',cancelled_at=now(),
  cancellation_reason=trim(p_reason),updated_at=now()
 where id=p_delivery_order_id and restaurant_id=p_restaurant_id;
 if v_order.restaurant_order_id is not null then
  update public.restaurant_orders set status='cancelled',updated_at=now()
   where id=v_order.restaurant_order_id and restaurant_id=p_restaurant_id
    and status not in ('completed','voided','cancelled');
 end if;
 return true;
end $$;

-- Reflect KOT/order progress in the delivery queue. A delivery becomes ready
-- only when every non-cancelled kitchen item is ready.
create or replace function public.sync_delivery_status_from_pos_order()
returns trigger language plpgsql security definer set search_path='' as $$
declare v_delivery_id uuid; v_target text;
begin
 if new.status is not distinct from old.status then return new; end if;
 if new.source<>'delivery' then return new; end if;
 select id into v_delivery_id from public.delivery_orders
  where restaurant_id=new.restaurant_id and restaurant_order_id=new.id;
 if v_delivery_id is null then return new; end if;
 if new.status='preparing' then v_target:='preparing';
 elsif new.status='ready' then v_target:='ready';
 elsif new.status='cancelled' then v_target:='cancelled';
 else return new; end if;
 update public.delivery_orders set status=v_target,
  preparation_started_at=case when v_target='preparing' then coalesce(preparation_started_at,now()) else preparation_started_at end,
  ready_at=case when v_target='ready' then coalesce(ready_at,now()) else ready_at end,
  preparation_minutes=case when v_target='ready' and preparation_started_at is not null
    then greatest(0,ceil(extract(epoch from (now()-preparation_started_at))/60.0)::integer)
    else preparation_minutes end,
  cancelled_at=case when v_target='cancelled' then coalesce(cancelled_at,now()) else cancelled_at end,
  updated_at=now()
 where id=v_delivery_id and restaurant_id=new.restaurant_id and status not in ('delivered','picked_up','cancelled');
 return new;
end $$;
drop trigger if exists delivery_pos_order_status_sync on public.restaurant_orders;
create trigger delivery_pos_order_status_sync after update of status on public.restaurant_orders
 for each row execute function public.sync_delivery_status_from_pos_order();

revoke all on function public.accept_delivery_order(uuid,uuid,text) from public,anon;
grant execute on function public.accept_delivery_order(uuid,uuid,text) to authenticated;
revoke all on function public.reject_delivery_order(uuid,uuid,text) from public,anon;
grant execute on function public.reject_delivery_order(uuid,uuid,text) to authenticated;
revoke all on function public.cancel_delivery_order(uuid,uuid,text) from public,anon;
grant execute on function public.cancel_delivery_order(uuid,uuid,text) to authenticated;
revoke all on function public.sync_delivery_status_from_pos_order() from public,anon,authenticated;

-- Keep the normalized KOT item projection synchronized with the kitchen
-- application's canonical restaurant_order_items status updates.
create or replace function public.sync_delivery_kot_item_status()
returns trigger language plpgsql security definer set search_path='' as $$
begin
 update public.kitchen_ticket_items kti set
  status=case new.status when 'pending' then 'queued' when 'preparing' then 'preparing'
    when 'ready' then 'ready' when 'cancelled' then 'cancelled' else kti.status end,
  updated_at=now()
 where kti.restaurant_id=new.restaurant_id and kti.order_item_id=new.id
  and new.status in ('pending','preparing','ready','cancelled');
 return new;
end $$;
drop trigger if exists delivery_kot_item_status_sync on public.restaurant_order_items;
create trigger delivery_kot_item_status_sync after update of status on public.restaurant_order_items
 for each row execute function public.sync_delivery_kot_item_status();
revoke all on function public.sync_delivery_kot_item_status() from public,anon,authenticated;


commit;
notify pgrst,'reload schema';
