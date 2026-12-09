-- Desired/confirmed store availability per Swiggy/Zomato outlet.
-- Provider delivery remains the responsibility of the trusted partner adapter.
begin;
create table if not exists public.online_store_availability (
 id uuid primary key default gen_random_uuid(),
 restaurant_id uuid not null references public.restaurants(id) on delete restrict,
 connection_id uuid not null,
 desired_available boolean not null,
 confirmed_available boolean,
 sync_status text not null default 'pending' check(sync_status in ('pending','synced','error')),
 revision integer not null default 1 check(revision>0),
 last_error_code text,last_error_message text,
 updated_by uuid not null references auth.users(id) on delete restrict,
 updated_at timestamptz not null default now(),
 unique(restaurant_id,connection_id),
 foreign key(restaurant_id,connection_id) references public.online_channel_connections(restaurant_id,id) on delete cascade
);
create index if not exists online_store_availability_status_idx on public.online_store_availability(restaurant_id,sync_status,updated_at desc);
alter table public.online_store_availability enable row level security;
revoke all on public.online_store_availability from anon;
grant select on public.online_store_availability to authenticated;
drop policy if exists "online store availability read admins" on public.online_store_availability;
create policy "online store availability read admins" on public.online_store_availability for select to authenticated using(public.has_restaurant_role(restaurant_id,array['owner','manager']));

create or replace function public.request_online_store_availability(p_restaurant_id uuid,p_connection_id uuid,p_desired_available boolean)
returns uuid language plpgsql security definer set search_path='' as $$
declare
 v_user uuid:=auth.uid(); v_channel text; v_external_outlet_id text; v_connection_status text;
 v_revision integer; v_sync_status text; v_desired boolean; v_outbox_id uuid;
begin
 if v_user is null then raise exception 'Authentication required' using errcode='28000'; end if;
 if not public.has_restaurant_role(p_restaurant_id,array['owner','manager']) then raise exception 'Only restaurant owners and managers can change marketplace store availability' using errcode='42501'; end if;
 if p_restaurant_id is null or p_connection_id is null or p_desired_available is null then raise exception 'Restaurant, outlet and availability are required' using errcode='22023'; end if;
 perform pg_advisory_xact_lock(hashtextextended(p_restaurant_id::text||':store:'||p_connection_id::text,0));
 select channel,external_outlet_id,connection_status into v_channel,v_external_outlet_id,v_connection_status from public.online_channel_connections where restaurant_id=p_restaurant_id and id=p_connection_id;
 if not found then raise exception 'Marketplace outlet not found' using errcode='P0002'; end if;
 if v_connection_status<>'active' then raise exception 'Only verified active partner outlets can queue store availability changes' using errcode='55000'; end if;
 select revision,sync_status,desired_available into v_revision,v_sync_status,v_desired from public.online_store_availability where restaurant_id=p_restaurant_id and connection_id=p_connection_id for update;
 if found and v_desired=p_desired_available and v_sync_status='synced' then return null; end if;
 if found and v_desired=p_desired_available and v_sync_status='pending' then
  select id into v_outbox_id from public.online_order_outbox where restaurant_id=p_restaurant_id and action='update_store_availability' and payload->>'connection_id'=p_connection_id::text and (payload->>'revision')::integer=v_revision order by created_at desc limit 1;
  return v_outbox_id;
 end if;
 if not found then
  v_revision:=1;
  insert into public.online_store_availability(restaurant_id,connection_id,desired_available,revision,updated_by) values(p_restaurant_id,p_connection_id,p_desired_available,v_revision,v_user);
 else
  v_revision:=v_revision+1;
  update public.online_store_availability set desired_available=p_desired_available,revision=v_revision,sync_status='pending',last_error_code=null,last_error_message=null,updated_by=v_user,updated_at=now() where restaurant_id=p_restaurant_id and connection_id=p_connection_id;
 end if;
 insert into public.online_order_outbox(restaurant_id,order_id,channel,action,idempotency_key,payload)
 values(p_restaurant_id,null,v_channel,'update_store_availability','store-availability:'||p_connection_id::text||':'||v_revision::text,jsonb_build_object('connection_id',p_connection_id,'external_outlet_id',v_external_outlet_id,'revision',v_revision,'desired_available',p_desired_available)) returning id into v_outbox_id;
 return v_outbox_id;
end; $$;

create or replace function public.apply_online_store_availability_outbox_result()
returns trigger language plpgsql security definer set search_path='' as $$
declare v_connection_id uuid; v_revision integer;
begin
 if new.action<>'update_store_availability' or new.delivery_status not in ('delivered','dead_letter') then return new; end if;
 v_connection_id:=(new.payload->>'connection_id')::uuid; v_revision:=(new.payload->>'revision')::integer;
 update public.online_store_availability set confirmed_available=case when new.delivery_status='delivered' then (new.payload->>'desired_available')::boolean else confirmed_available end,
 sync_status=case when new.delivery_status='delivered' then 'synced' else 'error' end,
 last_error_code=case when new.delivery_status='delivered' then null else new.last_error_code end,
 last_error_message=case when new.delivery_status='delivered' then null else new.last_error_message end,updated_at=now()
 where restaurant_id=new.restaurant_id and connection_id=v_connection_id and revision=v_revision;
 return new;
end; $$;
drop trigger if exists online_store_availability_outbox_result on public.online_order_outbox;
create trigger online_store_availability_outbox_result after update of delivery_status on public.online_order_outbox for each row execute function public.apply_online_store_availability_outbox_result();
revoke all on function public.request_online_store_availability(uuid,uuid,boolean) from public,anon;
grant execute on function public.request_online_store_availability(uuid,uuid,boolean) to authenticated;
commit;
notify pgrst,'reload schema';
