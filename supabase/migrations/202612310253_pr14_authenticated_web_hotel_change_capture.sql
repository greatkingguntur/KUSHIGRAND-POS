-- PR14: publish authenticated Web Hotel POS mutations into the same durable
-- cloud feed used by Android terminals. Paired-device writes retain their
-- registered device attribution; Web writes use a tenant-scoped synthetic
-- source device which is never credentialed for client authentication.
begin;

create table if not exists public.web_sync_device_registry (
  restaurant_id uuid primary key references public.restaurants(id) on delete restrict,
  device_id uuid not null unique,
  created_by uuid not null references auth.users(id) on delete restrict,
  created_at timestamptz not null default now(),
  foreign key (restaurant_id, device_id)
    references public.pos_devices(restaurant_id, id) on delete restrict
);

alter table public.web_sync_device_registry enable row level security;
revoke all on public.web_sync_device_registry from public, anon, authenticated;
grant select, insert, update on public.web_sync_device_registry to service_role;

create or replace function public.ensure_web_sync_device(
  p_restaurant_id uuid,
  p_actor_user_id uuid
) returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_device_id uuid;
begin
  if p_restaurant_id is null or p_actor_user_id is null
     or auth.uid() is distinct from p_actor_user_id then
    raise exception 'Authenticated Web actor is required' using errcode='42501';
  end if;

  if not exists (
    select 1 from public.restaurant_memberships m
    join public.restaurants r on r.id=m.restaurant_id
    where m.restaurant_id=p_restaurant_id and m.user_id=p_actor_user_id
      and m.status='active' and r.status='active'
  ) then
    raise exception 'Active restaurant membership required for Web sync' using errcode='42501';
  end if;

  -- Serialize first-use and device-replacement for this tenant.
  perform pg_advisory_xact_lock(hashtextextended(p_restaurant_id::text, 0));

  select registry.device_id into v_device_id
    from public.web_sync_device_registry registry
    join public.pos_devices d
      on d.restaurant_id=registry.restaurant_id and d.id=registry.device_id
   where registry.restaurant_id=p_restaurant_id and d.status='active'
   for update of registry;

  if v_device_id is not null then
    update public.pos_devices set last_seen_at=now(),updated_at=now()
     where restaurant_id=p_restaurant_id and id=v_device_id;
    return v_device_id;
  end if;

  insert into public.pos_devices(
    restaurant_id,display_name,app_role,platform,status,registered_by,last_seen_at
  ) values (
    p_restaurant_id,'Web Hotel POS Sync','master','web','active',p_actor_user_id,now()
  ) returning id into v_device_id;

  insert into public.web_sync_device_registry(restaurant_id,device_id,created_by)
  values(p_restaurant_id,v_device_id,p_actor_user_id)
  on conflict(restaurant_id) do update
    set device_id=excluded.device_id,created_by=excluded.created_by,created_at=now();

  return v_device_id;
end;
$$;

revoke all on function public.ensure_web_sync_device(uuid,uuid) from public,anon,authenticated;
grant execute on function public.ensure_web_sync_device(uuid,uuid) to service_role;

create or replace function public.capture_hotel_cloud_change()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row jsonb;
  v_hotel_id uuid;
  v_restaurant_id uuid;
  v_device_id uuid;
  v_actor_id uuid;
  v_entity_id text;
  v_operation text;
  v_entity_type text;
begin
  if tg_op = 'DELETE' then
    v_row := to_jsonb(old);
    v_operation := 'delete';
  else
    v_row := to_jsonb(new);
    v_operation := 'upsert';
  end if;

  if tg_table_name = 'hotel_properties' then
    v_hotel_id := (v_row->>'id')::uuid;
    v_restaurant_id := (v_row->>'restaurant_id')::uuid;
  else
    v_hotel_id := (v_row->>'hotel_id')::uuid;
    select hp.restaurant_id into v_restaurant_id
      from public.hotel_properties hp where hp.id=v_hotel_id;
  end if;

  if v_hotel_id is null or v_restaurant_id is null then
    raise exception 'Hotel sync tenant could not be resolved for %',tg_table_name
      using errcode='23503';
  end if;

  begin
    v_device_id := nullif(current_setting('app.pos_device_id',true),'')::uuid;
  exception when invalid_text_representation then
    raise exception 'Invalid POS device context for hotel sync' using errcode='22023';
  end;

  if v_device_id is null then
    -- Direct authenticated Web Hotel POS writes have no paired-terminal
    -- context. Attribute them to one stable tenant-scoped Web source device.
    -- Service-role canonical ingestion has no auth.uid(); it publishes its
    -- single event in ingest_sync_operation and must not create a second one.
    v_actor_id := auth.uid();
    if v_actor_id is null then
      if tg_op='DELETE' then return old; end if;
      return new;
    end if;
    v_device_id := public.ensure_web_sync_device(v_restaurant_id,v_actor_id);
  elsif not exists (
    select 1 from public.pos_devices d
    where d.id=v_device_id and d.restaurant_id=v_restaurant_id and d.status='active'
  ) then
    raise exception 'Active POS device does not belong to the hotel tenant'
      using errcode='42501';
  end if;

  v_entity_id := v_row->>'id';
  if v_entity_id is null then
    raise exception 'Hotel sync entity % must expose an id',tg_table_name using errcode='22023';
  end if;

  v_entity_type := case tg_table_name
    when 'hotel_properties' then 'hotel_property'
    when 'hotel_buildings' then 'hotel_building'
    when 'hotel_floors' then 'hotel_floor'
    when 'hotel_room_types' then 'hotel_room_type'
    when 'hotel_amenities' then 'hotel_amenity'
    when 'hotel_tariffs' then 'hotel_tariff'
    when 'hotel_rooms' then 'hotel_room'
    when 'hotel_guests' then 'hotel_guest'
    when 'hotel_reservations' then 'hotel_reservation'
    when 'hotel_reservation_room_allocations' then 'hotel_room_allocation'
    when 'hotel_housekeeping_tasks' then 'hotel_housekeeping_task'
    when 'hotel_maintenance_requests' then 'hotel_maintenance_request'
    when 'hotel_maintenance_work_orders' then 'hotel_maintenance_work_order'
    when 'hotel_guest_folios' then 'hotel_guest_folio'
    when 'hotel_guest_folio_charges' then 'hotel_folio_charge'
    when 'hotel_guest_folio_payments' then 'hotel_folio_payment'
    else null
  end;

  if v_entity_type is null then
    raise exception 'Hotel sync capture is not configured for %',tg_table_name
      using errcode='22023';
  end if;

  insert into public.cloud_change_events(
    restaurant_id,source_device_id,entity_type,entity_id,operation,schema_version,payload
  ) values (
    v_restaurant_id,v_device_id,v_entity_type,v_entity_id,v_operation,1,v_row
  );

  if tg_op='DELETE' then return old; end if;
  return new;
end;
$$;

revoke all on function public.capture_hotel_cloud_change() from public,anon,authenticated;
grant execute on function public.capture_hotel_cloud_change() to service_role;

comment on function public.capture_hotel_cloud_change() is
  'Publishes paired-device and authenticated Web Hotel POS mutations to the shared tenant cloud feed. Web events use a stable synthetic source device; service-role canonical ingestion publishes once through ingest_sync_operation.';

-- PR1's original trigger list predates amenities and tariffs. Install capture
-- triggers for these later-added canonical hotel entities as part of PR14.
do $$
declare
  v_table text;
begin
  foreach v_table in array array['hotel_amenities','hotel_tariffs'] loop
    if to_regclass(format('public.%I',v_table)) is not null then
      execute format('drop trigger if exists %I on public.%I',
        v_table||'_cloud_sync_capture',v_table);
      execute format(
        'create trigger %I after insert or update or delete on public.%I for each row execute function public.capture_hotel_cloud_change()',
        v_table||'_cloud_sync_capture',v_table);
    end if;
  end loop;
end;
$$;

commit;
