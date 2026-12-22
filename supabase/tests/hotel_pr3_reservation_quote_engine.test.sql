begin;
select plan(5);
select has_function('public','hotel_quote_reservation',array['uuid','uuid','date','date','integer','integer','integer','numeric','numeric','numeric','boolean'],'authoritative reservation quote function exists');
select ok(has_function_privilege('authenticated','public.hotel_quote_reservation(uuid,uuid,date,date,integer,integer,integer,numeric,numeric,numeric,boolean)','EXECUTE'),'authenticated clients can request a reservation quote');
select ok(not has_function_privilege('anon','public.hotel_quote_reservation(uuid,uuid,date,date,integer,integer,integer,numeric,numeric,numeric,boolean)','EXECUTE'),'anonymous clients cannot request tenant reservation quotes');
select throws_ok(
  $$select public.hotel_quote_reservation(null,null,date '2026-12-24',date '2026-12-24',1,1,0,0,0,0,false)$$,
  '22023','Check-out must be after check-in',
  'same-day checkout is rejected'
);
select throws_ok(
  $$select public.hotel_quote_reservation(null,null,date '2026-12-25',date '2026-12-24',1,1,0,0,0,0,false)$$,
  '22023','Check-out must be after check-in',
  'checkout before check-in is rejected'
);
select * from finish();
rollback;
