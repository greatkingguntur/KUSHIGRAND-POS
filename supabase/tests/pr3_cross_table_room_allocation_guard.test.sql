begin;
select plan(7);
select has_function('public','hotel_guard_reservation_allocation_overlap',array[]::text[],
  'single-room reservation writes check multi-room allocations');
select has_trigger('public','hotel_reservations','hotel_reservation_cross_allocation_guard',
  'reservation writes serialize against multi-room allocations');
select ok(exists(
  select 1 from pg_constraint
   where conrelid='public.hotel_reservations'::regclass
     and conname='hotel_reservations_room_dates_no_overlap'
     and contype='x'
), 'single-room reservations reject overlapping active date ranges');
select ok(exists(
  select 1 from pg_constraint
   where conrelid='public.hotel_reservation_room_allocations'::regclass
     and conname='hotel_reservation_allocations_no_overlap'
     and contype='x'
), 'multi-room allocations reject overlapping active date ranges');
select ok(has_function_privilege('authenticated',
  'public.hotel_guard_reservation_allocation_overlap()','EXECUTE') is false,
  'clients cannot invoke the guard function directly');
select ok(has_function_privilege('anon',
  'public.hotel_guard_reservation_allocation_overlap()','EXECUTE') is false,
  'anonymous clients cannot invoke the guard function directly');
select ok((select relrowsecurity from pg_class
  where oid='public.hotel_reservation_room_allocations'::regclass),
  'multi-room allocation records remain tenant protected by RLS');
select * from finish();
rollback;
