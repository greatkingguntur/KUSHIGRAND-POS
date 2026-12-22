begin;
select plan(11);
select has_table('public','hotel_room_service_cancellations',
  'room-service cancellation audit ledger exists');
select has_function('public','cancel_hotel_food_order',array['uuid','text'],
  'room-service cancellation RPC exists');
select has_function('public','hotel_room_service_order_history',array['uuid','uuid'],
  'tenant-guarded room-service history RPC exists');
select ok(has_function_privilege('authenticated',
  'public.hotel_room_service_order_history(uuid,uuid)','EXECUTE')
  and not has_function_privilege('anon',
  'public.hotel_room_service_order_history(uuid,uuid)','EXECUTE'),
  'only authenticated hotel staff can read room-service history');
select ok(
  pg_get_functiondef('public.emit_web_waiter_order_change()'::regprocedure)
    like '%kitchen_ticket_items%'
    and pg_get_functiondef('public.emit_web_waiter_order_change()'::regprocedure)
    like '%kot_tickets%',
  'Web order change events include complete KOT ticket and item snapshots for Android');
select ok((select relrowsecurity from pg_class
  where oid='public.hotel_room_service_cancellations'::regclass),
  'cancellation audit ledger has row-level security enabled');
select ok(not has_table_privilege('anon','public.hotel_room_service_cancellations','SELECT')
  and not has_table_privilege('authenticated','public.hotel_room_service_cancellations','SELECT'),
  'clients cannot directly read cancellation audit rows');
select ok(has_function_privilege('authenticated',
  'public.cancel_hotel_food_order(uuid,text)','EXECUTE')
  and not has_function_privilege('anon',
  'public.cancel_hotel_food_order(uuid,text)','EXECUTE'),
  'only authenticated users can invoke the cancellation RPC');
select ok(exists(select 1 from pg_constraint
  where conrelid='public.hotel_room_service_cancellations'::regclass
    and contype='u' and pg_get_constraintdef(oid)='UNIQUE (order_id)'),
  'a room-service order can only be cancelled once');
select ok(exists(select 1 from pg_constraint
  where conrelid='public.hotel_room_service_cancellations'::regclass
    and conname='hotel_room_service_cancellations_original_amount_paise_check'),
  'original charged amount is retained as a non-negative audit value');
select ok(exists(select 1 from pg_proc p
  join pg_namespace n on n.oid=p.pronamespace
  where n.nspname='public' and p.proname='cancel_hotel_food_order'
    and p.prosecdef and coalesce(array_to_string(p.proconfig,','),'') like '%search_path=""%'),
  'cancellation runs through a hardened privileged function');
select * from finish();
rollback;
