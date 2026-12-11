begin;
select plan(7);

select ok(
  exists (
    select 1
      from information_schema.columns
     where table_schema = 'public'
       and table_name = 'cloud_change_events'
       and column_name = 'source_device_id'
       and is_nullable = 'NO'
  ),
  'every durable cloud event requires its originating device'
);

select ok(
  exists (
    select 1
      from pg_constraint
     where conrelid = 'public.cloud_change_events'::regclass
       and conname = 'cloud_change_events_source_device_fk'
       and contype = 'f'
  ),
  'source device is constrained to a device in the same restaurant'
);

select ok(
  position('source_device_id' in pg_get_functiondef(
    'public.read_cloud_changes(uuid,uuid,uuid,bigint,integer)'::regprocedure
  )) > 0,
  'cloud feed reader includes source_device_id in returned events'
);

select ok(
  has_function_privilege(
    'service_role',
    'public.ingest_sync_operation(uuid,uuid,uuid,text,text,text,text,integer,jsonb)',
    'EXECUTE'
  ),
  'trusted backend can submit canonical sync operations'
);

select ok(
  not has_function_privilege(
    'authenticated',
    'public.ingest_sync_operation(uuid,uuid,uuid,text,text,text,text,integer,jsonb)',
    'EXECUTE'
  ),
  'authenticated clients cannot bypass trusted ingestion'
);

select ok(
  not has_function_privilege(
    'authenticated',
    'public.read_cloud_changes(uuid,uuid,uuid,bigint,integer)',
    'EXECUTE'
  ),
  'authenticated clients cannot bypass the trusted feed reader'
);

select ok(
  exists (
    select 1
      from pg_indexes
     where schemaname = 'public'
       and tablename = 'sync_operation_receipts'
       and indexdef ilike '%(restaurant_id, device_id, idempotency_key)%'
       and indexdef ilike '%UNIQUE%'
  ),
  'idempotency receipts are unique per restaurant and source device'
);

select * from finish();
rollback;
