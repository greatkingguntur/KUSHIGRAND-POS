begin;

select plan(8);

select has_table('public', 'restaurant_staff_invitations',
  'restaurant-scoped staff invitation ledger exists');
select ok(
  (select relrowsecurity from pg_class where oid = 'public.restaurant_staff_invitations'::regclass),
  'staff invitation ledger has RLS enabled'
);
select ok(
  not has_table_privilege('anon', 'public.restaurant_staff_invitations', 'SELECT'),
  'anonymous users cannot read staff invitations'
);
select ok(
  not has_table_privilege('authenticated', 'public.restaurant_staff_invitations', 'INSERT'),
  'authenticated clients cannot forge staff invitations'
);
select ok(
  has_table_privilege('service_role', 'public.restaurant_staff_invitations', 'INSERT'),
  'trusted edge functions can create invitations'
);
select ok(
  has_function_privilege('authenticated', 'public.accept_restaurant_staff_invitation(uuid)', 'EXECUTE'),
  'authenticated users can accept invitations through the guarded RPC'
);
select ok(
  not has_function_privilege('anon', 'public.accept_restaurant_staff_invitation(uuid)', 'EXECUTE'),
  'anonymous users cannot accept staff invitations'
);
select ok(
  (select prosecdef from pg_proc where oid = 'public.accept_restaurant_staff_invitation(uuid)'::regprocedure),
  'invitation acceptance is implemented as a security-definer transaction'
);

select * from finish();
rollback;
