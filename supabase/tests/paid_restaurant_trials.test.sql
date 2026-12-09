begin;
select plan(11);

select has_column('public','subscription_plans','trial_price_paise','plans store a paid trial fee');
select has_column('public','restaurant_subscriptions','trial_payment_reference','trial stores its payment reference');
select has_table('public','subscription_payment_receipts','payment receipts are retained separately');
select has_function('public','start_paid_restaurant_trial',array['uuid','uuid','uuid','text','integer'],'paid trial activation RPC exists');
select ok(
  not has_function_privilege('authenticated','public.start_paid_restaurant_trial(uuid,uuid,uuid,text,integer)','EXECUTE'),
  'restaurant clients cannot self-activate paid trials'
);
select ok(
  has_function_privilege('service_role','public.start_paid_restaurant_trial(uuid,uuid,uuid,text,integer)','EXECUTE'),
  'trusted backend can activate paid trials'
);
select ok(
  not has_table_privilege('authenticated','public.subscription_payment_receipts','SELECT'),
  'restaurant clients cannot read payment receipt ledger'
);
select ok(
  position('trial_price_paise' in pg_get_functiondef('public.save_subscription_plan(uuid,uuid,text,text,text,integer,integer,integer,integer,integer,integer,jsonb,boolean)'::regprocedure)) > 0,
  'plan management persists paid trial pricing'
);
select ok(
  position('p_amount_paise is distinct from v_plan.trial_price_paise' in pg_get_functiondef('public.start_paid_restaurant_trial(uuid,uuid,uuid,text,integer)'::regprocedure)) > 0,
  'paid trial activation requires exact configured payment amount'
);
select ok(
  not exists (
    select 1 from pg_constraint
     where conrelid = 'public.restaurant_subscriptions'::regclass
       and conname = 'restaurant_subscriptions_paid_trial_check'
  ),
  'free trials do not require paid trial details'
);
select ok(
  not exists (
    select 1 from public.subscription_plans
     where is_active and (trial_days <> 3 or trial_price_paise <> 0)
  ),
  'active plans provide the free 3-day trial'
);

select * from finish();
rollback;
