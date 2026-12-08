-- A verified outlet may support outbound operations without inbound order relay.
begin;
create or replace function public.register_online_channel_capabilities(
 p_restaurant_id uuid,p_connection_id uuid,p_capabilities jsonb,p_verification_reference text default null
)
returns void language plpgsql security definer set search_path='' as $$
declare v_key text; v_any_supported boolean;
begin
 if coalesce(auth.role(),'')<>'service_role' then raise exception 'Trusted partner verification service required' using errcode='42501'; end if;
 if p_restaurant_id is null or p_connection_id is null or jsonb_typeof(p_capabilities)<>'object' then raise exception 'Restaurant, outlet and capability object are required' using errcode='22023'; end if;
 for v_key in select jsonb_object_keys(p_capabilities) loop
  if v_key not in ('receives_orders','accepts_orders','updates_order_status','updates_item_availability','updates_store_availability','provides_settlements','provides_rider_updates') then raise exception 'Unsupported partner capability key: %',v_key using errcode='22023'; end if;
  if jsonb_typeof(p_capabilities->v_key)<>'boolean' then raise exception 'Capability values must be booleans' using errcode='22023'; end if;
 end loop;
 if not (p_capabilities ? 'receives_orders') then raise exception 'receives_orders capability must be explicitly verified' using errcode='22023'; end if;
 perform 1 from public.online_channel_connections where restaurant_id=p_restaurant_id and id=p_connection_id for update;
 if not found then raise exception 'Marketplace outlet not found' using errcode='P0002'; end if;
 v_any_supported:=coalesce((p_capabilities->>'receives_orders')::boolean,false)
  or coalesce((p_capabilities->>'accepts_orders')::boolean,false)
  or coalesce((p_capabilities->>'updates_order_status')::boolean,false)
  or coalesce((p_capabilities->>'updates_item_availability')::boolean,false)
  or coalesce((p_capabilities->>'updates_store_availability')::boolean,false)
  or coalesce((p_capabilities->>'provides_settlements')::boolean,false)
  or coalesce((p_capabilities->>'provides_rider_updates')::boolean,false);
 insert into public.online_channel_capabilities(
  restaurant_id,connection_id,receives_orders,accepts_orders,updates_order_status,updates_item_availability,
  updates_store_availability,provides_settlements,provides_rider_updates,verification_reference,verified_at,updated_at
 ) values(
  p_restaurant_id,p_connection_id,coalesce((p_capabilities->>'receives_orders')::boolean,false),
  coalesce((p_capabilities->>'accepts_orders')::boolean,false),coalesce((p_capabilities->>'updates_order_status')::boolean,false),
  coalesce((p_capabilities->>'updates_item_availability')::boolean,false),coalesce((p_capabilities->>'updates_store_availability')::boolean,false),
  coalesce((p_capabilities->>'provides_settlements')::boolean,false),coalesce((p_capabilities->>'provides_rider_updates')::boolean,false),
  nullif(left(trim(coalesce(p_verification_reference,'')),240),''),now(),now()
 ) on conflict(restaurant_id,connection_id) do update set
  receives_orders=excluded.receives_orders,accepts_orders=excluded.accepts_orders,updates_order_status=excluded.updates_order_status,
  updates_item_availability=excluded.updates_item_availability,updates_store_availability=excluded.updates_store_availability,
  provides_settlements=excluded.provides_settlements,provides_rider_updates=excluded.provides_rider_updates,
  verification_reference=excluded.verification_reference,verified_at=now(),updated_at=now();
 update public.online_channel_connections set connection_status=case when v_any_supported then 'active' else 'paused' end,
  last_verified_at=now(),last_error_code=null,last_error_at=null,updated_at=now()
 where restaurant_id=p_restaurant_id and id=p_connection_id;
end; $$;
revoke all on function public.register_online_channel_capabilities(uuid,uuid,jsonb,text) from public,anon,authenticated;
grant execute on function public.register_online_channel_capabilities(uuid,uuid,jsonb,text) to service_role;
commit;
notify pgrst,'reload schema';
