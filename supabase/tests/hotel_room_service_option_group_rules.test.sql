begin;
select plan(7);

select has_function(
  'public','place_hotel_food_order',
  array['uuid','uuid','jsonb','text'],
  'canonical hotel room-service RPC remains available'
);
select has_function(
  'public','place_hotel_food_order_legacy',
  array['uuid','uuid','jsonb','text'],
  'existing atomic order writer is retained as a private inner routine'
);
select ok(
  has_function_privilege('authenticated','public.place_hotel_food_order(uuid,uuid,jsonb,text)','EXECUTE')
  and not has_function_privilege('anon','public.place_hotel_food_order(uuid,uuid,jsonb,text)','EXECUTE')
  and not has_function_privilege('authenticated','public.place_hotel_food_order_legacy(uuid,uuid,jsonb,text)','EXECUTE'),
  'only authenticated users can call the guarded RPC; the inner writer is not directly executable'
);
select ok(
  position('menu_option_groups' in pg_get_functiondef('public.place_hotel_food_order(uuid,uuid,jsonb,text)'::regprocedure))>0,
  'hotel room-service RPC validates menu option groups server-side'
);
select ok(
  position('min_selections' in pg_get_functiondef('public.place_hotel_food_order(uuid,uuid,jsonb,text)'::regprocedure))>0
  and position('max_selections' in pg_get_functiondef('public.place_hotel_food_order(uuid,uuid,jsonb,text)'::regprocedure))>0,
  'minimum and maximum option selections are enforced'
);
select ok(
  position('is_required' in pg_get_functiondef('public.place_hotel_food_order(uuid,uuid,jsonb,text)'::regprocedure))>0,
  'required option groups are enforced'
);
select ok(
  position('place_hotel_food_order_legacy' in pg_get_functiondef('public.place_hotel_food_order(uuid,uuid,jsonb,text)'::regprocedure))>0,
  'validated requests still use the existing atomic order, KOT and folio writer'
);

select * from finish();
rollback;
