begin;
select plan(10);

select ok(
  (select column_default like '%active%' from information_schema.columns
   where table_schema='public' and table_name='restaurants' and column_name='status'),
  'new restaurants are active immediately without manual approval'
);
select ok(
  (select pg_get_constraintdef(oid) not like '%pending%'
   from pg_constraint where conrelid='public.restaurants'::regclass and conname='restaurants_status_check'),
  'restaurant status constraint excludes the obsolete pending approval state'
);
select ok(
  has_function_privilege('service_role','public.set_restaurant_platform_status(uuid,uuid,text,text)','EXECUTE'),
  'trusted platform backend can approve a restaurant'
);
select ok(
  not has_function_privilege('authenticated','public.set_restaurant_platform_status(uuid,uuid,text,text)','EXECUTE'),
  'restaurant owners cannot self-approve'
);
select ok(
  has_function_privilege('authenticated','public.register_pos_device(uuid,text,text,text,text)','EXECUTE'),
  'owners use guarded device registration RPC'
);
select ok(
  position('active Master POS' in pg_get_functiondef('public.register_pos_device(uuid,text,text,text,text)'::regprocedure)) > 0,
  'companion POS registration requires an active Master POS'
);
select ok(
  position('Activate the Master POS' in pg_get_functiondef('public.activate_pos_device(uuid,uuid)'::regprocedure)) > 0,
  'companion POS activation requires an active Master POS'
);
select ok(
  position('v_role in (''waiter'', ''kitchen'')' in pg_get_functiondef('public.register_pos_device(uuid,text,text,text,text)'::regprocedure)) > 0,
  'Billing POS can be registered independently of Master POS'
);
select ok(
  position('v_device_role in (''waiter'', ''kitchen'')' in pg_get_functiondef('public.activate_pos_device(uuid,uuid)'::regprocedure)) > 0,
  'Billing POS can be activated independently of Master POS'
);
select ok(
  position('restaurant_approved' in pg_get_functiondef('public.set_restaurant_platform_status(uuid,uuid,text,text)'::regprocedure)) > 0,
  'platform approval is recorded as a distinct audit action'
);

select * from finish();
rollback;
