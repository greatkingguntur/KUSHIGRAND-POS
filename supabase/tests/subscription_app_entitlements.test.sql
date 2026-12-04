begin;
select plan(14);

select has_function('public','restaurant_has_app_entitlement',array['uuid','text'],'app entitlement helper exists');
select ok(
  position('enabled_apps' in pg_get_functiondef('public.restaurant_has_app_entitlement(uuid,text)'::regprocedure)) > 0,
  'entitlement helper requires explicit enabled_apps'
);
select ok(
  position('trial_ends_at > now()' in pg_get_functiondef('public.restaurant_has_app_entitlement(uuid,text)'::regprocedure)) > 0,
  'expired trials do not grant app access'
);
select ok(
  position('current_period_ends_at > now()' in pg_get_functiondef('public.restaurant_has_app_entitlement(uuid,text)'::regprocedure)) > 0,
  'expired paid periods do not grant app access'
);
select ok(
  position('restaurant_has_app_entitlement(p_restaurant_id,v_role)' in pg_get_functiondef('public.register_pos_device(uuid,text,text,text,text)'::regprocedure)) > 0,
  'registration requires an app entitlement'
);
select ok(
  position('restaurant_has_app_entitlement(p_restaurant_id,v_device_role)' in pg_get_functiondef('public.activate_pos_device(uuid,uuid)'::regprocedure)) > 0,
  'activation rechecks the app entitlement'
);
select ok(
  position('v_role in (''waiter'', ''kitchen'')' in pg_get_functiondef('public.register_pos_device(uuid,text,text,text,text)'::regprocedure)) > 0,
  'Waiter and Kitchen still require an active Master'
);
select ok(
  position($q$jsonb_typeof(p_features->'enabled_apps') is distinct from 'array'$q$ in pg_get_functiondef('public.save_subscription_plan(uuid,uuid,text,text,text,integer,integer,integer,integer,integer,integer,jsonb,boolean)'::regprocedure)) > 0,
  'missing enabled_apps is rejected rather than passing through SQL null semantics'
);
select ok(
  position('enabled_apps' in pg_get_functiondef('public.save_subscription_plan(uuid,uuid,text,text,text,integer,integer,integer,integer,integer,integer,jsonb,boolean)'::regprocedure)) > 0,
  'Super Admin plan saves validate app entitlements'
);
select ok(
  not has_function_privilege('anon','public.restaurant_has_app_entitlement(uuid,text)','EXECUTE'),
  'anonymous users cannot inspect entitlements'
);
select ok(
  has_function_privilege('authenticated','public.register_pos_device(uuid,text,text,text,text)','EXECUTE'),
  'authenticated owners use guarded device registration'
);

select ok(
  position('restaurant_has_app_entitlement(p_restaurant_id, v_app_role)' in pg_get_functiondef('public.ingest_sync_operation(uuid,uuid,uuid,text,text,text,text,integer,jsonb)'::regprocedure)) > 0,
  'cloud sync ingestion rechecks the active device app entitlement'
);
select ok(
  position('restaurant_has_app_entitlement(p_restaurant_id, v_app_role)' in pg_get_functiondef('public.read_cloud_changes(uuid,uuid,uuid,bigint,integer)'::regprocedure)) > 0,
  'cloud change feed rechecks the active device app entitlement'
);
select ok(
  not has_function_privilege('authenticated','public.ingest_sync_operation(uuid,uuid,uuid,text,text,text,text,integer,jsonb)','EXECUTE'),
  'authenticated clients cannot bypass trusted sync ingestion'
);

select * from finish();
rollback;
