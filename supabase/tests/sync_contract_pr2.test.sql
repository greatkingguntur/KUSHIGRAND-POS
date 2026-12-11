begin;
select plan(9);

select has_function(
  'public', 'apply_sync_canonical_entity',
  array['uuid','uuid','text','text','text','jsonb'],
  'canonical entity dispatcher is installed'
);

select ok(
  has_function_privilege(
    'service_role',
    'public.apply_sync_canonical_entity(uuid,uuid,text,text,text,jsonb)',
    'EXECUTE'
  ),
  'only trusted backend role is granted canonical dispatcher access'
);

select ok(
  not has_function_privilege(
    'authenticated',
    'public.apply_sync_canonical_entity(uuid,uuid,text,text,text,jsonb)',
    'EXECUTE'
  ),
  'authenticated clients cannot call canonical dispatcher directly'
);

select ok(
  position('apply_sync_canonical_entity' in pg_get_functiondef(
    'public.ingest_sync_operation(uuid,uuid,uuid,text,text,text,text,integer,jsonb)'::regprocedure
  )) > 0,
  'trusted ingestion invokes canonical mutation in its transaction'
);

select ok(
  position('on conflict (restaurant_id, id) do update' in lower(pg_get_functiondef(
    'public.apply_sync_canonical_entity_pr4_base(uuid,uuid,text,text,text,jsonb)'::regprocedure
  ))) > 0,
  'canonical upserts are stable-ID idempotent updates'
);

select ok(
  position('unsupported canonical entity type' in lower(pg_get_functiondef(
    'public.apply_sync_canonical_entity_pr4_base(uuid,uuid,text,text,text,jsonb)'::regprocedure
  ))) > 0,
  'unknown entity types are rejected explicitly'
);

select ok(
  position('restaurant_id = p_restaurant_id' in lower(pg_get_functiondef(
    'public.apply_sync_canonical_entity_pr4_base(uuid,uuid,text,text,text,jsonb)'::regprocedure
  ))) > 0,
  'canonical updates are constrained to the active tenant'
);

select ok(
  position('p_operation = ''delete''' in lower(pg_get_functiondef(
    'public.apply_sync_canonical_entity_pr4_base(uuid,uuid,text,text,text,jsonb)'::regprocedure
  ))) > 0,
  'catalogue and table deletion uses explicit tombstone behavior'
);

select ok(
  position('v_role not in' in lower(pg_get_functiondef(
    'public.apply_sync_canonical_entity_pr4_base(uuid,uuid,text,text,text,jsonb)'::regprocedure
  ))) > 0,
  'catalogue and table writes enforce owner or manager role'
);

select * from finish();
rollback;
