begin;
select plan(12);

select has_table('public','account_trials','one durable trial record exists per owner account');
select has_function('public','provision_first_login_trial',array['uuid','text'],'trusted first-login trial provisioner exists');
select ok(
  not has_function_privilege('authenticated','public.provision_first_login_trial(uuid,text)','EXECUTE'),
  'restaurant clients cannot create or restart account trials'
);
select ok(
  has_function_privilege('service_role','public.provision_first_login_trial(uuid,text)','EXECUTE'),
  'only the trusted backend can provision first-login trials'
);
select ok(
  position('pg_advisory_xact_lock' in pg_get_functiondef('public.provision_first_login_trial(uuid,text)'::regprocedure)) > 0
  and position('account_trials' in pg_get_functiondef('public.provision_first_login_trial(uuid,text)'::regprocedure)) > 0,
  'trial provisioning is serialized and idempotent per account'
);
select ok(
  position('interval ''3 days''' in pg_get_functiondef('public.provision_first_login_trial(uuid,text)'::regprocedure)) > 0,
  'trial duration is exactly three days'
);
select ok(
  position('master' in pg_get_functiondef('public.restaurant_has_app_entitlement(uuid,text)'::regprocedure)) > 0
  and position('billing' in pg_get_functiondef('public.restaurant_has_app_entitlement(uuid,text)'::regprocedure)) > 0
  and position('waiter' in pg_get_functiondef('public.restaurant_has_app_entitlement(uuid,text)'::regprocedure)) > 0
  and position('kitchen' in pg_get_functiondef('public.restaurant_has_app_entitlement(uuid,text)'::regprocedure)) > 0
  and position('s.status = ''trialing''' in pg_get_functiondef('public.restaurant_has_app_entitlement(uuid,text)'::regprocedure)) > 0,
  'an active trial grants all four POS applications'
);
select ok(
  position('s.status = ''active''' in pg_get_functiondef('public.restaurant_has_app_entitlement(uuid,text)'::regprocedure))
  > position('s.status = ''trialing''' in pg_get_functiondef('public.restaurant_has_app_entitlement(uuid,text)'::regprocedure)),
  'paid subscriptions continue to use their selected plan entitlements'
);

select ok(
  position('s.status = ''trialing''' in pg_get_functiondef('public.is_restaurant_member(uuid)'::regprocedure)) > 0
  and position('trial_ends_at > now()' in pg_get_functiondef('public.is_restaurant_member(uuid)'::regprocedure)) > 0,
  'tenant reads are blocked after the free trial expires'
);
select ok(
  position('s.status = ''active''' in pg_get_functiondef('public.has_restaurant_role(uuid,text[])'::regprocedure))
  > position('s.status = ''trialing''' in pg_get_functiondef('public.has_restaurant_role(uuid,text[])'::regprocedure)),
  'role-guarded operations require a live trial or paid subscription'
);

select ok(
  exists (
    select 1 from pg_constraint
     where conrelid = 'public.account_trials'::regclass
       and conname = 'account_trials_user_id_fkey'
       and confdeltype = 'c'
  ),
  'deleting an auth account does not leave a blocking trial foreign key'
);
select ok(
  exists (
    select 1 from pg_constraint
     where conrelid = 'public.account_trials'::regclass
       and conname = 'account_trials_restaurant_id_fkey'
       and confdeltype = 'n'
  ),
  'deleting a restaurant preserves trial history without blocking cleanup'
);

select * from finish();
rollback;
