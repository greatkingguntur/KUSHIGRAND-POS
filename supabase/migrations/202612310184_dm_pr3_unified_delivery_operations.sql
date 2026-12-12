-- DM-PR3: centralized delivery operations, preparation targets and ordered marketplace status ingestion.
begin;

alter table public.delivery_orders
 add column if not exists estimated_preparation_minutes integer
  check(estimated_preparation_minutes is null or estimated_preparation_minutes between 1 and 1440);

alter table public.delivery_marketplace_order_links
 add column if not exists provider_status_version bigint not null default 0
  check(provider_status_version>=0),
 add column if not exists provider_status_updated_at timestamptz,
 add column if not exists provider_status_metadata jsonb not null default '{}'::jsonb
  check(jsonb_typeof(provider_status_metadata)='object');

create index if not exists delivery_marketplace_provider_status_idx
 on public.delivery_marketplace_order_links(restaurant_id,connection_id,provider_status_updated_at desc);

-- Managers can set an ETA while the kitchen is working. The actual preparation_minutes
-- field remains reserved for the measured duration written when the KOT becomes ready.
create or replace function public.set_delivery_preparation_time(
 p_restaurant_id uuid,p_delivery_order_id uuid,p_estimated_minutes integer
) returns timestamptz language plpgsql security definer set search_path='' as $$
declare v_order public.delivery_orders%rowtype; v_eta timestamptz;
begin
 if auth.uid() is null or not public.has_restaurant_role(p_restaurant_id,array['owner','manager','server','cashier','kitchen']) then
  raise exception 'delivery_preparation_access_denied' using errcode='42501';
 end if;
 if p_estimated_minutes is null or p_estimated_minutes<1 or p_estimated_minutes>1440 then
  raise exception 'invalid_preparation_minutes' using errcode='22023';
 end if;
 select * into v_order from public.delivery_orders
  where restaurant_id=p_restaurant_id and id=p_delivery_order_id for update;
 if not found then raise exception 'delivery_order_not_found' using errcode='P0002'; end if;
 if v_order.status not in ('confirmed','preparing') then
  raise exception 'delivery_order_not_in_preparation' using errcode='55000';
 end if;
 v_eta:=now()+make_interval(mins=>p_estimated_minutes);
 update public.delivery_orders set estimated_preparation_minutes=p_estimated_minutes,
  estimated_preparation_completed_at=v_eta,updated_at=now()
 where restaurant_id=p_restaurant_id and id=p_delivery_order_id;
 insert into public.delivery_tracking_events(restaurant_id,delivery_order_id,event_type,
  from_status,to_status,actor_user_id,actor_type,notes,metadata)
 values(p_restaurant_id,p_delivery_order_id,'preparation_time_updated',v_order.status,v_order.status,
  auth.uid(),'user','Estimated preparation time updated',
  jsonb_build_object('estimated_minutes',p_estimated_minutes,'estimated_ready_at',v_eta));
 return v_eta;
end $$;
revoke all on function public.set_delivery_preparation_time(uuid,uuid,integer) from public,anon;
grant execute on function public.set_delivery_preparation_time(uuid,uuid,integer) to authenticated;

-- Provider status data remains in its own link ledger. A provider event can advance canonical
-- tracking only when it is newer and the transition is monotonic. Delayed events are retained
-- in the webhook inbox but cannot roll the customer-facing order backwards.
create or replace function public.apply_marketplace_delivery_status_event(
 p_connection_id uuid,p_provider_order_id text,p_provider_event_version bigint,
 p_provider_updated_at timestamptz,p_provider_status text,p_provider_event_id text,
 p_metadata jsonb default '{}'::jsonb
) returns jsonb language plpgsql security definer set search_path='' as $$
declare
 v_link public.delivery_marketplace_order_links%rowtype;
 v_order public.delivery_orders%rowtype;
 v_target text; v_rank integer; v_current_rank integer; v_applied boolean:=false;
begin
 if coalesce(auth.role(),'')<>'service_role' then
  raise exception 'service_role_required' using errcode='42501';
 end if;
 if nullif(trim(coalesce(p_provider_order_id,'')),'') is null
  or nullif(trim(coalesce(p_provider_event_id,'')),'') is null
  or nullif(trim(coalesce(p_provider_status,'')),'') is null
  or coalesce(p_provider_event_version,0)<0
  or jsonb_typeof(coalesce(p_metadata,'{}'::jsonb))<>'object' then
  raise exception 'invalid_provider_status_event' using errcode='22023';
 end if;
 select * into v_link from public.delivery_marketplace_order_links
  where connection_id=p_connection_id and provider_order_id=p_provider_order_id for update;
 if not found then raise exception 'marketplace_order_link_not_found' using errcode='P0002'; end if;
 select * into v_order from public.delivery_orders
  where restaurant_id=v_link.restaurant_id and id=v_link.delivery_order_id for update;
 if not found then raise exception 'delivery_order_not_found' using errcode='P0002'; end if;

 if (p_provider_updated_at is not null and v_link.provider_status_updated_at is not null
      and p_provider_updated_at<=v_link.provider_status_updated_at)
   or (p_provider_updated_at is null and p_provider_event_version>0
      and p_provider_event_version<=v_link.provider_status_version) then
  insert into public.delivery_tracking_events(restaurant_id,delivery_order_id,event_type,actor_type,metadata)
  values(v_link.restaurant_id,v_link.delivery_order_id,'marketplace_status_stale','partner',
   jsonb_build_object('provider_event_id',p_provider_event_id,'provider_status',p_provider_status,
    'provider_event_version',p_provider_event_version,'provider_updated_at',p_provider_updated_at));
  return jsonb_build_object('accepted',true,'stale',true,'applied',false);
 end if;

 v_target:=case lower(p_provider_status)
  when 'new' then 'pending' when 'created' then 'pending' when 'placed' then 'pending'
  when 'accepted' then 'confirmed' when 'confirmed' then 'confirmed'
  when 'preparing' then 'preparing' when 'in_preparation' then 'preparing'
  when 'ready' then 'ready' when 'ready_for_pickup' then 'ready'
  when 'picked_up' then 'picked_up' when 'picked-up' then 'picked_up'
  when 'out_for_delivery' then 'picked_up' when 'delivered' then 'delivered'
  when 'completed' then 'delivered' when 'cancelled' then 'cancelled'
  when 'canceled' then 'cancelled' when 'rejected' then 'cancelled'
  else null end;

 update public.delivery_marketplace_order_links set provider_status=p_provider_status,
  provider_status_version=greatest(provider_status_version,coalesce(p_provider_event_version,0)),
  provider_status_updated_at=coalesce(p_provider_updated_at,provider_status_updated_at),
  provider_status_metadata=coalesce(p_metadata,'{}'::jsonb),updated_at=now()
 where id=v_link.id;

 if v_target is not null then
  v_rank:=case v_target when 'pending' then 0 when 'confirmed' then 1 when 'preparing' then 2
   when 'ready' then 3 when 'assigned' then 4 when 'picked_up' then 5 when 'delivered' then 6 else 7 end;
  v_current_rank:=case v_order.status when 'pending' then 0 when 'confirmed' then 1
   when 'preparing' then 2 when 'ready' then 3 when 'assigned' then 4
   when 'picked_up' then 5 when 'delivered' then 6 else 7 end;
  if v_order.status not in ('cancelled','failed') and v_target not in ('cancelled')
    and v_rank>=v_current_rank and v_target is distinct from v_order.status then
   perform set_config('app.delivery_provider_event','on',true);
   update public.delivery_orders set status=v_target,
    confirmed_at=case when v_target='confirmed' then coalesce(confirmed_at,now()) else confirmed_at end,
    picked_up_at=case when v_target='picked_up' then coalesce(picked_up_at,now()) else picked_up_at end,
    delivered_at=case when v_target='delivered' then coalesce(delivered_at,now()) else delivered_at end,
    cancelled_at=case when v_target='cancelled' then coalesce(cancelled_at,now()) else cancelled_at end,
    updated_at=now()
   where restaurant_id=v_link.restaurant_id and id=v_link.delivery_order_id;
   v_applied:=true;
  elsif v_target='cancelled' and v_order.status not in ('picked_up','delivered','cancelled','failed') then
   perform set_config('app.delivery_provider_event','on',true);
   update public.delivery_orders set status='cancelled',cancelled_at=coalesce(cancelled_at,now()),updated_at=now()
    where restaurant_id=v_link.restaurant_id and id=v_link.delivery_order_id;
   v_applied:=true;
  end if;
 end if;
 insert into public.delivery_tracking_events(restaurant_id,delivery_order_id,event_type,
  from_status,to_status,actor_type,metadata)
 values(v_link.restaurant_id,v_link.delivery_order_id,
  case when v_applied then 'marketplace_status_applied' else 'marketplace_status_recorded' end,
  v_order.status,case when v_applied then v_target else v_order.status end,'partner',
  jsonb_build_object('provider_event_id',p_provider_event_id,'provider_status',p_provider_status,
   'provider_event_version',p_provider_event_version,'provider_updated_at',p_provider_updated_at,
   'metadata',coalesce(p_metadata,'{}'::jsonb)));
 return jsonb_build_object('accepted',true,'stale',false,'applied',v_applied,'canonical_status',
  case when v_applied then v_target else v_order.status end);
end $$;
revoke all on function public.apply_marketplace_delivery_status_event(uuid,text,bigint,timestamptz,text,text,jsonb) from public,anon,authenticated;
grant execute on function public.apply_marketplace_delivery_status_event(uuid,text,bigint,timestamptz,text,text,jsonb) to service_role;

-- Do not echo an inbound provider status change straight back to the same provider.
create or replace function public.queue_marketplace_delivery_status()
returns trigger language plpgsql security definer set search_path='' as $$
declare v_link public.delivery_marketplace_order_links%rowtype; v_status text;
begin
 if new.status is not distinct from old.status
  or current_setting('app.delivery_provider_event',true)='on' then return new; end if;
 for v_link in select l.* from public.delivery_marketplace_order_links l
  join public.delivery_partner_connections c on c.id=l.connection_id and c.restaurant_id=l.restaurant_id
  where l.restaurant_id=new.restaurant_id and l.delivery_order_id=new.id
   and c.connection_status='active' and c.live_enabled
   and coalesce((c.capabilities->>'status_outbound')::boolean,false)
 loop
  v_status:=case new.status when 'confirmed' then 'accepted' when 'cancelled' then 'cancelled'
   when 'preparing' then 'preparing' when 'ready' then 'ready' when 'picked_up' then 'picked_up'
   when 'delivered' then 'delivered' else null end;
  if v_status is not null then
   insert into public.delivery_marketplace_status_outbox(restaurant_id,connection_id,delivery_order_id,
    provider_order_id,event_key,target_status,payload)
   values(new.restaurant_id,v_link.connection_id,new.id,v_link.provider_order_id,
    new.status,v_status,jsonb_build_object('provider_order_id',v_link.provider_order_id,'status',v_status))
   on conflict(connection_id,provider_order_id,event_key) do nothing;
  end if;
 end loop;
 return new;
end $$;
revoke all on function public.queue_marketplace_delivery_status() from public,anon,authenticated;

commit;
notify pgrst,'reload schema';
