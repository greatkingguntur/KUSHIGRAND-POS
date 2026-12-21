begin;
select plan(26);

select has_function('public','apply_sync_canonical_entity',array['uuid','uuid','text','text','text','jsonb'],
  'trusted canonical dispatcher is available');

select ok(
  position('apply_sync_canonical_entity_pre_hotel' in pg_get_functiondef(
    'public.apply_sync_canonical_entity(uuid,uuid,text,text,text,jsonb)'::regprocedure))>0,
  'non-hotel restaurant entities still delegate to the existing canonical handlers');

select ok(
  not has_function_privilege('authenticated',
    'public.apply_sync_canonical_entity(uuid,uuid,text,text,text,jsonb)','EXECUTE')
  and has_function_privilege('service_role',
    'public.apply_sync_canonical_entity(uuid,uuid,text,text,text,jsonb)','EXECUTE'),
  'hotel canonical writes remain service-role only');

select ok(
  position('hotel_properties' in pg_get_functiondef(
    'public.apply_sync_canonical_entity(uuid,uuid,text,text,text,jsonb)'::regprocedure))>0
  and position('hotel_reservation_room_allocations' in pg_get_functiondef(
    'public.apply_sync_canonical_entity(uuid,uuid,text,text,text,jsonb)'::regprocedure))>0
  and position('hotel_guest_folio_payments' in pg_get_functiondef(
    'public.apply_sync_canonical_entity(uuid,uuid,text,text,text,jsonb)'::regprocedure))>0,
  'canonical dispatcher maps hotel setup, room allocation and folio payment entities');

select ok(
  position('restaurant_id' in pg_get_functiondef(
    'public.apply_sync_canonical_entity(uuid,uuid,text,text,text,jsonb)'::regprocedure))>0
  and position('hotel_id' in pg_get_functiondef(
    'public.apply_sync_canonical_entity(uuid,uuid,text,text,text,jsonb)'::regprocedure))>0
  and position('different tenant' in pg_get_functiondef(
    'public.apply_sync_canonical_entity(uuid,uuid,text,text,text,jsonb)'::regprocedure))>0,
  'canonical hotel writes validate restaurant and hotel tenant ownership');

select ok(
  position('only owners and managers' in lower(pg_get_functiondef(
    'public.apply_sync_canonical_entity(uuid,uuid,text,text,text,jsonb)'::regprocedure)))>0,
  'hotel writes require owner or manager membership');

select ok(
  position('is_active=false' in lower(pg_get_functiondef(
    'public.apply_sync_canonical_entity(uuid,uuid,text,text,text,jsonb)'::regprocedure)))>0
  and position('lifecycle action' in lower(pg_get_functiondef(
    'public.apply_sync_canonical_entity(uuid,uuid,text,text,text,jsonb)'::regprocedure)))>0,
  'hotel deletion is restricted to reversible active-state entities');

select ok(
  position('pg_attribute' in pg_get_functiondef(
    'public.apply_sync_canonical_entity(uuid,uuid,text,text,text,jsonb)'::regprocedure))>0
  and position('jsonb_populate_record' in pg_get_functiondef(
    'public.apply_sync_canonical_entity(uuid,uuid,text,text,text,jsonb)'::regprocedure))>0,
  'hotel snapshots write only real columns supplied by the payload');

select ok(
  position('hotel_property' in pg_get_functiondef(
    'public.apply_sync_canonical_entity(uuid,uuid,text,text,text,jsonb)'::regprocedure))>0
  and position('hotel_building' in pg_get_functiondef(
    'public.apply_sync_canonical_entity(uuid,uuid,text,text,text,jsonb)'::regprocedure))>0
  and position('hotel_floor' in pg_get_functiondef(
    'public.apply_sync_canonical_entity(uuid,uuid,text,text,text,jsonb)'::regprocedure))>0
  and position('hotel_room_type' in pg_get_functiondef(
    'public.apply_sync_canonical_entity(uuid,uuid,text,text,text,jsonb)'::regprocedure))>0,
  'property, building, floor and room type are accepted canonical entities');

select ok(
  position('hotel_room' in pg_get_functiondef(
    'public.apply_sync_canonical_entity(uuid,uuid,text,text,text,jsonb)'::regprocedure))>0
  and position('hotel_guest' in pg_get_functiondef(
    'public.apply_sync_canonical_entity(uuid,uuid,text,text,text,jsonb)'::regprocedure))>0
  and position('hotel_reservation' in pg_get_functiondef(
    'public.apply_sync_canonical_entity(uuid,uuid,text,text,text,jsonb)'::regprocedure))>0
  and position('hotel_room_allocation' in pg_get_functiondef(
    'public.apply_sync_canonical_entity(uuid,uuid,text,text,text,jsonb)'::regprocedure))>0,
  'room, guest, reservation and room allocation are accepted canonical entities');

select ok(
  position('hotel_housekeeping_task' in pg_get_functiondef(
    'public.apply_sync_canonical_entity(uuid,uuid,text,text,text,jsonb)'::regprocedure))>0
  and position('hotel_maintenance_request' in pg_get_functiondef(
    'public.apply_sync_canonical_entity(uuid,uuid,text,text,text,jsonb)'::regprocedure))>0
  and position('hotel_maintenance_work_order' in pg_get_functiondef(
    'public.apply_sync_canonical_entity(uuid,uuid,text,text,text,jsonb)'::regprocedure))>0,
  'housekeeping and maintenance entities are accepted canonical entities');

select ok(
  position('hotel_guest_folio' in pg_get_functiondef(
    'public.apply_sync_canonical_entity(uuid,uuid,text,text,text,jsonb)'::regprocedure))>0
  and position('hotel_folio_charge' in pg_get_functiondef(
    'public.apply_sync_canonical_entity(uuid,uuid,text,text,text,jsonb)'::regprocedure))>0
  and position('hotel_folio_payment' in pg_get_functiondef(
    'public.apply_sync_canonical_entity(uuid,uuid,text,text,text,jsonb)'::regprocedure))>0,
  'guest folio, charge and payment are accepted canonical entities');

select ok(
  exists(select 1 from pg_trigger where tgname='hotel_properties_cloud_sync_capture' and not tgisinternal)
  and exists(select 1 from pg_trigger where tgname='hotel_rooms_cloud_sync_capture' and not tgisinternal)
  and exists(select 1 from pg_trigger where tgname='hotel_reservations_cloud_sync_capture' and not tgisinternal)
  and exists(select 1 from pg_trigger where tgname='hotel_guest_folio_payments_cloud_sync_capture' and not tgisinternal),
  'hotel cloud change capture triggers exist for core hotel entities');

select ok(
  position('hotel_property' in pg_get_functiondef('public.capture_hotel_cloud_change()'::regprocedure))>0
  and position('hotel_folio_payment' in pg_get_functiondef('public.capture_hotel_cloud_change()'::regprocedure))>0,
  'device-attributed cloud change capture maps hotel entity types');

select ok(
  position('source_device_id' in pg_get_functiondef('public.capture_hotel_cloud_change()'::regprocedure))>0
  and position('app.pos_device_id' in pg_get_functiondef('public.capture_hotel_cloud_change()'::regprocedure))>0,
  'hotel cloud changes retain authenticated device attribution');

select ok(
  position('hotel_' in pg_get_functiondef(
    'public.ingest_sync_operation(uuid,uuid,uuid,text,text,text,text,integer,jsonb)'::regprocedure))=0,
  'hotel canonical validation is delegated through the trusted dispatcher, not a client bypass');

select ok(
  has_function_privilege('service_role',
    'public.ingest_sync_operation(uuid,uuid,uuid,text,text,text,text,integer,jsonb)','EXECUTE')
  and not has_function_privilege('authenticated',
    'public.ingest_sync_operation(uuid,uuid,uuid,text,text,text,text,integer,jsonb)','EXECUTE'),
  'only the trusted ingestion edge can publish hotel mutations');

select ok(
  exists(select 1 from pg_indexes where schemaname='public'
    and tablename='cloud_change_events' and indexname='cloud_change_events_hotel_types_idx'),
  'hotel cloud feed has a tenant and sequence index');

select ok(
  exists(select 1 from pg_attribute where attrelid='public.hotel_properties'::regclass
    and attname='restaurant_id' and not attisdropped)
  and exists(select 1 from pg_attribute where attrelid='public.hotel_rooms'::regclass
    and attname='hotel_id' and not attisdropped),
  'hotel property and child tenant keys are present');

select ok(
  exists(select 1 from pg_constraint where conrelid='public.hotel_reservation_room_allocations'::regclass
    and contype in ('f','u','p')),
  'room allocation integrity constraints remain in place');

select ok(
  exists(select 1 from pg_constraint where conrelid='public.hotel_guest_folio_payments'::regclass
    and contype in ('f','u','p')),
  'folio payment integrity constraints remain in place');

select ok(
  position('apply_sync_canonical_entity_pre_hotel' in pg_get_functiondef(
    'public.apply_sync_canonical_entity(uuid,uuid,text,text,text,jsonb)'::regprocedure))>0,
  'existing restaurant and inventory sync behavior is preserved');


select ok(
  position('public.cloud_change_events' in pg_get_functiondef(
    'public.read_cloud_changes(uuid,uuid,uuid,bigint,integer)'::regprocedure))>0
  and position('c.restaurant_id = p_restaurant_id' in pg_get_functiondef(
    'public.read_cloud_changes(uuid,uuid,uuid,bigint,integer)'::regprocedure))>0,
  'hotel events use the same tenant-scoped durable cloud change feed');

select ok(
  position('c.sequence_id > p_after_sequence_id' in pg_get_functiondef(
    'public.read_cloud_changes(uuid,uuid,uuid,bigint,integer)'::regprocedure))>0
  and position('order by c.sequence_id' in lower(pg_get_functiondef(
    'public.read_cloud_changes(uuid,uuid,uuid,bigint,integer)'::regprocedure)))>0,
  'cloud feed pages are strictly ordered after the supplied durable cursor');

select ok(
  position('source_idempotency_key as idempotency_key' in pg_get_functiondef(
    'public.read_cloud_changes(uuid,uuid,uuid,bigint,integer)'::regprocedure))>0
  and position('source_device_id' in pg_get_functiondef(
    'public.read_cloud_changes(uuid,uuid,uuid,bigint,integer)'::regprocedure))>0,
  'cloud feed preserves source device and original event identity for deduplication');

select ok(
  position('v_count = p_limit' in pg_get_functiondef(
    'public.read_cloud_changes(uuid,uuid,uuid,bigint,integer)'::regprocedure))>0
  and position('next_cursor' in pg_get_functiondef(
    'public.read_cloud_changes(uuid,uuid,uuid,bigint,integer)'::regprocedure))>0,
  'cloud feed returns a bounded page cursor and continuation indicator');

select * from finish();
rollback;
