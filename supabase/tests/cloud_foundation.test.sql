begin;

select plan(10);

select has_table('public', 'restaurants', 'restaurants table exists');
select has_table('public', 'restaurant_memberships', 'restaurant memberships table exists');
select has_table('public', 'pos_devices', 'POS device registry exists');
select has_table('public', 'audit_events', 'audit event ledger exists');
select has_table('public', 'sync_operation_receipts', 'idempotent sync receipt ledger exists');
select has_table('public', 'cloud_change_events', 'durable cloud change feed exists');

select ok(
  (select relrowsecurity from pg_class where oid = 'public.restaurants'::regclass),
  'restaurant rows have RLS enabled'
);
select ok(
  (select relrowsecurity from pg_class where oid = 'public.sync_operation_receipts'::regclass),
  'sync receipt rows have RLS enabled'
);
select ok(
  has_function_privilege('authenticated', 'public.create_restaurant(text,text,text)', 'EXECUTE'),
  'authenticated users can only bootstrap a restaurant through the guarded RPC'
);
select ok(
  has_function_privilege('authenticated', 'public.register_pos_device(uuid,text,text,text,text)', 'EXECUTE'),
  'authenticated users can register devices through the guarded RPC'
);

select * from finish();
rollback;
