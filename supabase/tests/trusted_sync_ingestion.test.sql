begin;
select plan(6);

select ok(
  has_function_privilege(
    'authenticated',
    'public.activate_pos_device(uuid,uuid)',
    'EXECUTE'
  ),
  'authenticated owners and managers can request device activation through guarded RPC'
);
select ok(
  has_function_privilege(
    'service_role',
    'public.ingest_sync_operation(uuid,uuid,uuid,text,text,text,text,integer,jsonb)',
    'EXECUTE'
  ),
  'trusted backend can ingest sync operations'
);
select ok(
  not has_function_privilege(
    'authenticated',
    'public.ingest_sync_operation(uuid,uuid,uuid,text,text,text,text,integer,jsonb)',
    'EXECUTE'
  ),
  'authenticated clients cannot call privileged sync ingestion'
);
select ok(
  not has_function_privilege(
    'anon',
    'public.ingest_sync_operation(uuid,uuid,uuid,text,text,text,text,integer,jsonb)',
    'EXECUTE'
  ),
  'anonymous clients cannot call privileged sync ingestion'
);

select ok(
  exists (
    select 1 from pg_constraint
     where conrelid = 'public.sync_operation_receipts'::regclass
       and conname = 'sync_operation_receipts_operation_check'
       and pg_get_constraintdef(oid) like '%upsert%'
       and pg_get_constraintdef(oid) like '%delete%'
       and not convalidated
  ),
  'new sync receipts reject unhandled command operations while retaining historical rows'
);
select ok(
  exists (
    select 1 from pg_constraint
     where conrelid = 'public.cloud_change_events'::regclass
       and conname = 'cloud_change_events_operation_check'
       and pg_get_constraintdef(oid) like '%upsert%'
       and pg_get_constraintdef(oid) like '%delete%'
       and not convalidated
  ),
  'new cloud feed events reject unhandled command operations while retaining historical rows'
);

select * from finish();
rollback;
