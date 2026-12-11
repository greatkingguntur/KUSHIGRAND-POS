begin;
select plan(7);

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
select ok(
  exists (
    select 1
      from information_schema.columns
     where table_schema = 'public'
       and table_name = 'cloud_change_events'
       and column_name = 'source_device_id'
       and is_nullable = 'NO'
  ),
  'every persisted cloud change event has a required source device'
);
select ok(
  position(
    'source_device_id' in pg_get_functiondef(
      'public.read_cloud_changes(uuid,uuid,uuid,bigint,integer)'::regprocedure
    )
  ) > 0,
  'change-feed payload exposes source_device_id'
);
select ok(
  position(
    'sequence_id' in pg_get_functiondef(
      'public.read_cloud_changes(uuid,uuid,uuid,bigint,integer)'::regprocedure
    )
  ) > 0,
  'change-feed payload retains the ordered sequence cursor'
);

select * from finish();
rollback;
