begin;
select plan(4);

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

select * from finish();
rollback;
