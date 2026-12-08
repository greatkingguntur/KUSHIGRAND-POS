begin;
select plan(12);

select ok(
  exists (select 1 from information_schema.columns where table_schema='public' and table_name='online_order_outbox' and column_name='locked_by'),
  'outbox supports worker leases'
);
select ok(
  has_function_privilege('authenticated','public.request_online_order_status(uuid,uuid,text)','EXECUTE'),
  'authenticated users can request role-guarded status transitions'
);
select ok(
  not has_function_privilege('anon','public.request_online_order_status(uuid,uuid,text)','EXECUTE'),
  'anonymous users cannot request status transitions'
);
select ok(
  has_function_privilege('service_role','public.claim_online_order_outbox(text,integer)','EXECUTE'),
  'trusted worker can claim outbox rows'
);
select ok(
  not has_function_privilege('authenticated','public.claim_online_order_outbox(text,integer)','EXECUTE'),
  'browser clients cannot claim worker jobs'
);
select ok(
  has_function_privilege('service_role','public.finish_online_order_outbox(uuid,text,boolean,text,text)','EXECUTE'),
  'trusted worker can complete or retry outbox jobs'
);
select ok(
  not has_function_privilege('anon','public.finish_online_order_outbox(uuid,text,boolean,text,text)','EXECUTE'),
  'anonymous users cannot finish outbox jobs'
);
select ok(
  (select prosecdef from pg_proc where oid='public.claim_online_order_outbox(text,integer)'::regprocedure),
  'claim RPC uses controlled security-definer execution'
);
select ok(
  (select exists(select 1 from unnest(coalesce(proconfig,array[]::text[])) setting where setting like 'search_path=%')
   from pg_proc where oid='public.finish_online_order_outbox(uuid,text,boolean,text,text)'::regprocedure),
  'finish RPC pins its search path'
);
select ok(
  exists(select 1 from pg_indexes where schemaname='public' and indexname='online_order_outbox_claim_idx'),
  'pending outbox work has a claim index'
);
select ok(
  exists(select 1 from pg_constraint where conrelid='public.online_order_outbox'::regclass and contype='u'),
  'outbox retains a unique idempotency constraint'
);

select ok(exists(select 1 from pg_indexes where schemaname='public' and indexname='online_order_outbox_one_pending_status_per_order_uidx'),
  'an order cannot have multiple pending marketplace status commands');
select * from finish();
rollback;
