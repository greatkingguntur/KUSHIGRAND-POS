begin;
select plan(4);
select has_function('public','hotel_sync_room_from_reservation',array[]::text[],'room state sync trigger function exists');
select has_trigger('public','hotel_reservations','hotel_reservation_room_state_sync','reservation writes synchronize room state');
select ok((select count(*)=1 from pg_constraint where conname='hotel_reservations_room_dates_no_overlap'),'active room date overlap exclusion constraint is installed');
select ok((select relrowsecurity from pg_class where oid='public.hotel_reservations'::regclass),'reservation table enforces row level security');
select * from finish();
rollback;
