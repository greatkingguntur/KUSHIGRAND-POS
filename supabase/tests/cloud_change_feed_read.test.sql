begin;
select plan(4);

select ok(
  has_function_privilege(
    'service_role',
    'public.read_cloud_changes(uuid,uuid,uuid,bigint,integer)',
    'EXECUTE'
  ),
  'trusted backend can read the cloud change feed'
);
select ok(
  not has_function_privilege(
    'authenticated',
    'public.read_cloud_changes(uuid,uuid,uuid,bigint,integer)',
    'EXECUTE'
  ),
  'authenticated clients cannot bypass the authenticated feed endpoint'
);
select ok(
  not has_function_privilege(
    'anon',
    'public.read_cloud_changes(uuid,uuid,uuid,bigint,integer)',
    'EXECUTE'
  ),
  'anonymous clients cannot read the cloud change feed'
);
select ok(
  (select relrowsecurity from pg_class where oid = 'public.cloud_change_events'::regclass),
  'cloud change events remain protected by row-level security'
);

select * from finish();
rollback;
