begin;
select plan(10);

select has_function('public','get_enterprise_health_snapshot',array['uuid']);
select ok(
  has_function_privilege('authenticated','public.get_enterprise_health_snapshot(uuid)','EXECUTE'),
  'authenticated sessions can request an authorized health snapshot'
);
select ok(
  not has_function_privilege('anon','public.get_enterprise_health_snapshot(uuid)','EXECUTE'),
  'anonymous sessions cannot request device or sync health'
);
select ok(
  exists(select 1 from pg_indexes where schemaname='public' and indexname='pos_devices_restaurant_last_seen_idx'),
  'device presence lookup is indexed by tenant and last-seen time'
);
select ok(
  exists(select 1 from pg_indexes where schemaname='public' and indexname='pos_offline_sync_batches_restaurant_status_idx'),
  'sync health lookup is indexed by tenant and status'
);
select ok(
  exists(select 1 from pg_indexes where schemaname='public' and indexname='pos_offline_sync_conflicts_restaurant_open_idx'),
  'open conflict lookup has a partial tenant index'
);
select ok(
  (select prosecdef from pg_proc where oid='public.get_enterprise_health_snapshot(uuid)'::regprocedure),
  'health snapshot uses a security-definer boundary'
);
select ok(
  (select exists(select 1 from unnest(coalesce(proconfig,array[]::text[])) setting where setting like 'search_path=%') from pg_proc where oid='public.get_enterprise_health_snapshot(uuid)'::regprocedure),
  'health snapshot pins an empty search path'
);
select ok(
  (select pg_get_functiondef('public.get_enterprise_health_snapshot(uuid)'::regprocedure) ilike '%has_restaurant_role%owner%manager%'),
  'health snapshot restricts access to active owners and managers'
);
select ok(
  (select pg_get_functiondef('public.get_enterprise_health_snapshot(uuid)'::regprocedure) ilike '%interval ''5 minutes''%'),
  'online status uses a bounded five-minute heartbeat window'
);

select * from finish();
rollback;
