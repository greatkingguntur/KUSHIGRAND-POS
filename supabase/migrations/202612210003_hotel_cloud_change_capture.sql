-- PR1: capture hotel-domain mutations in the authenticated restaurant cloud feed.
begin;
create or replace function public.capture_hotel_cloud_change()
returns trigger language plpgsql security definer set search_path = ''
as $$
declare
  v_row jsonb; v_hotel_id uuid; v_restaurant_id uuid;
  v_entity_id text; v_operation text; v_entity_type text;
begin
  if tg_op = 'DELETE' then v_row := to_jsonb(old); v_operation := 'delete';
  else v_row := to_jsonb(new); v_operation := 'upsert'; end if;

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
    else null end;
  if v_entity_type is null then
    raise exception 'Hotel sync capture is not configured for %', tg_table_name using errcode = '22023';
  end if;

  insert into public.cloud_change_events(restaurant_id,entity_type,entity_id,operation,schema_version,payload)
  values(v_restaurant_id,v_entity_type,v_entity_id,v_operation,1,v_row);

  if tg_op = 'DELETE' then return old; end if;
  return new;
end;
$$;
revoke all on function public.capture_hotel_cloud_change() from public,anon,authenticated;
grant execute on function public.capture_hotel_cloud_change() to service_role;

do $$
declare v_table text;
begin
  foreach v_table in array array[
    'hotel_properties','hotel_buildings','hotel_floors','hotel_room_types','hotel_rooms',
    'hotel_guests','hotel_reservations','hotel_reservation_room_allocations',
    'hotel_housekeeping_tasks','hotel_maintenance_requests','hotel_maintenance_work_orders',
    'hotel_guest_folios','hotel_guest_folio_charges','hotel_guest_folio_payments'
  ] loop
    if to_regclass(format('public.%I',v_table)) is not null then
      execute format('drop trigger if exists %I on public.%I',v_table||'_cloud_sync_capture',v_table);
      execute format(
        'create trigger %I after insert or update or delete on public.%I for each row execute function public.capture_hotel_cloud_change()',
        v_table||'_cloud_sync_capture',v_table);
    end if;
  end loop;
end;
$$;
create index if not exists cloud_change_events_hotel_types_idx
  on public.cloud_change_events(restaurant_id,entity_type,sequence_id)
  where entity_type like 'hotel\_%';
commit;
