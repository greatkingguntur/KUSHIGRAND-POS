-- PR1 hardening: every captured hotel change must carry a real, tenant-owned
-- POS device. Administrative/bootstrap writes without a device context are not
-- cloud-originated sync events; paired terminals publish through ingest_sync_operation.
begin;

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
  v_entity_id text;
  v_operation text;
  v_entity_type text;
begin
  -- The caller must explicitly establish this transaction-local context after
  -- authenticating a paired terminal. Never guess a device or use the first
  -- active device: that would corrupt origin attribution across terminals.
  begin
    v_device_id := nullif(current_setting('app.pos_device_id', true), '')::uuid;
  exception when invalid_text_representation then
    raise exception 'Invalid POS device context for hotel sync' using errcode = '22023';
  end;

  -- Unattributed administrative/bootstrap writes are intentionally excluded.
  -- Device-originated writes are captured only after tenant and device checks.
  if v_device_id is null then
    if tg_op = 'DELETE' then return old; end if;
    return new;
  end if;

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
      from public.hotel_properties hp where hp.id = v_hotel_id;
  end if;

  if v_hotel_id is null or v_restaurant_id is null then
    raise exception 'Hotel sync tenant could not be resolved for %', tg_table_name using errcode = '23503';
  end if;

  if not exists (
    select 1 from public.pos_devices d
     where d.id = v_device_id
       and d.restaurant_id = v_restaurant_id
       and d.status = 'active'
  ) then
    raise exception 'Active POS device does not belong to the hotel tenant' using errcode = '42501';
  end if;

  v_entity_id := v_row->>'id';
  if v_entity_id is null then
    raise exception 'Hotel sync entity % must expose an id', tg_table_name using errcode = '22023';
  end if;

  v_entity_type := case tg_table_name
    when 'hotel_properties' then 'hotel_property'
    when 'hotel_buildings' then 'hotel_building'
    when 'hotel_floors' then 'hotel_floor'
    when 'hotel_room_types' then 'hotel_room_type'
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
    raise exception 'Hotel sync capture is not configured for %', tg_table_name using errcode = '22023';
  end if;

  insert into public.cloud_change_events(
    restaurant_id, source_device_id, entity_type, entity_id,
    operation, schema_version, payload
  ) values (
    v_restaurant_id, v_device_id, v_entity_type, v_entity_id,
    v_operation, 1, v_row
  );

  if tg_op = 'DELETE' then return old; end if;
  return new;
end;
$$;

revoke all on function public.capture_hotel_cloud_change() from public, anon, authenticated;
grant execute on function public.capture_hotel_cloud_change() to service_role;

comment on function public.capture_hotel_cloud_change() is
  'Captures device-attributed hotel mutations only when app.pos_device_id is set to an active device belonging to the same restaurant. Unattributed bootstrap/admin writes are excluded; paired terminals publish through ingest_sync_operation.';

commit;
