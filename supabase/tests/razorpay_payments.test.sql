begin;

select plan(7);

select has_table('public', 'razorpay_payment_intents',
  'Razorpay payment intent ledger exists');
select has_table('public', 'razorpay_webhook_events',
  'Razorpay webhook event ledger exists');
select ok(
  (select relrowsecurity from pg_class where oid = 'public.razorpay_payment_intents'::regclass),
  'Razorpay payment intents have RLS enabled'
);
select ok(
  (select relrowsecurity from pg_class where oid = 'public.razorpay_webhook_events'::regclass),
  'Razorpay webhook events have RLS enabled'
);
select ok(
  not has_table_privilege('anon', 'public.razorpay_payment_intents', 'SELECT')
  and not has_table_privilege('authenticated', 'public.razorpay_payment_intents', 'SELECT'),
  'client roles cannot read payment intent records directly'
);
select ok(
  not has_table_privilege('anon', 'public.razorpay_webhook_events', 'SELECT')
  and not has_table_privilege('authenticated', 'public.razorpay_webhook_events', 'SELECT'),
  'client roles cannot read webhook records directly'
);
select ok(
  has_table_privilege('service_role', 'public.razorpay_payment_intents', 'SELECT,INSERT,UPDATE')
  and has_table_privilege('service_role', 'public.razorpay_webhook_events', 'SELECT,INSERT,UPDATE'),
  'trusted edge functions can manage payment and webhook records'
);

select * from finish();
rollback;
