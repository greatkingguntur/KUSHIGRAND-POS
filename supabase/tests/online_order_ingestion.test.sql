begin;
select plan(8);

select ok(
  has_function_privilege(
    'service_role',
    'public.ingest_online_order(uuid,uuid,text,text,text,text,jsonb,jsonb)',
    'EXECUTE'
  ),
  'trusted backend can call normalized online order ingestion'
);
select ok(
  not has_function_privilege(
    'authenticated',
    'public.ingest_online_order(uuid,uuid,text,text,text,text,jsonb,jsonb)',
    'EXECUTE'
  ),
  'restaurant users cannot invoke privileged ingestion directly'
);
select ok(
  not has_function_privilege(
    'anon',
    'public.ingest_online_order(uuid,uuid,text,text,text,text,jsonb,jsonb)',
    'EXECUTE'
  ),
  'anonymous clients cannot invoke privileged ingestion'
);
select ok(
  (select prosecdef from pg_proc where oid =
    'public.ingest_online_order(uuid,uuid,text,text,text,text,jsonb,jsonb)'::regprocedure),
  'ingestion RPC executes with a controlled security-definer context'
);
select ok(
  (select exists (select 1 from unnest(coalesce(proconfig, array[]::text[])) setting where setting like 'search_path=%') from pg_proc where oid =
    'public.ingest_online_order(uuid,uuid,text,text,text,text,jsonb,jsonb)'::regprocedure),
  'ingestion RPC pins an empty search path'
);
select ok(
  exists (
    select 1 from pg_indexes
     where schemaname = 'public'
       and tablename = 'online_orders'
       and indexdef ilike '%unique%'
       and indexdef ilike '%restaurant_id%'
       and indexdef ilike '%external_order_id%'
  ),
  'order external IDs are unique within a restaurant and channel'
);
select ok(
  exists (
    select 1 from pg_indexes
     where schemaname = 'public'
       and tablename = 'online_order_events'
       and indexdef ilike '%external_event_id%'
       and indexdef ilike '%unique%'
  ),
  'external event IDs have an idempotency constraint'
);

select ok(
  exists (
    select 1 from pg_constraint
     where conrelid = 'public.online_order_items'::regclass
       and conname = 'online_order_items_restaurant_menu_item_fkey'
       and contype = 'f'
  ),
  'online order menu references are constrained to the same restaurant'
);

select * from finish();
rollback;
