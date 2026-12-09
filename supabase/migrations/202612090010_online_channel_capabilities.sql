-- Capability registry populated only by the trusted, certified partner adapter.
begin;
create table if not exists public.online_channel_capabilities (
 id uuid primary key default gen_random_uuid(),
 restaurant_id uuid not null,
 connection_id uuid not null,
 receives_orders boolean not null default false,
 accepts_orders boolean not null default false,
 updates_order_status boolean not null default false,
 updates_item_availability boolean not null default false,
 updates_store_availability boolean not null default false,
 provides_settlements boolean not null default false,
 provides_rider_updates boolean not null default false,
 verification_reference text,
 verified_at timestamptz not null default now(),
 created_at timestamptz not null default now(),
 updated_at timestamptz not null default now(),
 unique(restaurant_id,connection_id),
 foreign key(restaurant_id,connection_id) references public.online_channel_connections(restaurant_id,id) on delete cascade
);
create index if not exists online_channel_capabilities_connection_idx on public.online_channel_capabilities(restaurant_id,connection_id);
alter table public.online_channel_capabilities enable row level security;
revoke all on public.online_channel_capabilities from anon;
grant select on public.online_channel_capabilities to authenticated;
drop policy if exists "online channel capabilities read admins" on public.online_channel_capabilities;
create policy "online channel capabilities read admins" on public.online_channel_capabilities for select to authenticated using(public.has_restaurant_role(restaurant_id,array['owner','manager']));

create or replace function public.register_online_channel_capabilities(
 p_restaurant_id uuid,p_connection_id uuid,p_capabilities jsonb,p_verification_reference text default null
)
returns void language plpgsql security definer set search_path='' as $$
declare v_key text; v_channel text;
begin
 if coalesce(auth.role(),'')<>'service_role' then raise exception 'Trusted partner verification service required' using errcode='42501'; end if;
 if p_restaurant_id is null or p_connection_id is null or jsonb_typeof(p_capabilities)<>'object' then raise exception 'Restaurant, outlet and capability object are required' using errcode='22023'; end if;
 for v_key in select jsonb_object_keys(p_capabilities) loop
  if v_key not in ('receives_orders','accepts_orders','updates_order_status','updates_item_availability','updates_store_availability','provides_settlements','provides_rider_updates') then
   raise exception 'Unsupported partner capability key: %',v_key using errcode='22023';
  end if;
  if jsonb_typeof(p_capabilities->v_key)<>'boolean' then raise exception 'Capability values must be booleans' using errcode='22023'; end if;
 end loop;
 if not (p_capabilities ? 'receives_orders') then raise exception 'receives_orders capability must be explicitly verified' using errcode='22023'; end if;
 select channel into v_channel from public.online_channel_connections where restaurant_id=p_restaurant_id and id=p_connection_id for update;
 if not found then raise exception 'Marketplace outlet not found' using errcode='P0002'; end if;
 insert into public.online_channel_capabilities(
  restaurant_id,connection_id,receives_orders,accepts_orders,updates_order_status,
  updates_item_availability,updates_store_availability,provides_settlements,
  provides_rider_updates,verification_reference,verified_at,updated_at
 ) values(
  p_restaurant_id,p_connection_id,
  coalesce((p_capabilities->>'receives_orders')::boolean,false),
  coalesce((p_capabilities->>'accepts_orders')::boolean,false),
  coalesce((p_capabilities->>'updates_order_status')::boolean,false),
  coalesce((p_capabilities->>'updates_item_availability')::boolean,false),
  coalesce((p_capabilities->>'updates_store_availability')::boolean,false),
  coalesce((p_capabilities->>'provides_settlements')::boolean,false),
  coalesce((p_capabilities->>'provides_rider_updates')::boolean,false),
  nullif(left(trim(coalesce(p_verification_reference,'')),240),''),now(),now()
 ) on conflict(restaurant_id,connection_id) do update set
  receives_orders=excluded.receives_orders,accepts_orders=excluded.accepts_orders,
  updates_order_status=excluded.updates_order_status,updates_item_availability=excluded.updates_item_availability,
  updates_store_availability=excluded.updates_store_availability,provides_settlements=excluded.provides_settlements,
  provides_rider_updates=excluded.provides_rider_updates,verification_reference=excluded.verification_reference,
  verified_at=now(),updated_at=now();
 update public.online_channel_connections set
  connection_status=case when coalesce((p_capabilities->>'receives_orders')::boolean,false) then 'active' else 'paused' end,
  last_verified_at=now(),last_error_code=null,last_error_at=null,updated_at=now()
 where restaurant_id=p_restaurant_id and id=p_connection_id;
end; $$;
revoke all on function public.register_online_channel_capabilities(uuid,uuid,jsonb,text) from public,anon,authenticated;
grant execute on function public.register_online_channel_capabilities(uuid,uuid,jsonb,text) to service_role;
commit;
notify pgrst,'reload schema';
