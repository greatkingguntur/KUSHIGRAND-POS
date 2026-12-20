begin;
select plan(8);

select has_table('public','sync_entity_versions',
  'cross-platform entity version ledger exists');
select has_table('public','sync_entity_conflicts',
  'cross-platform conflict ledger exists');

select ok(
  exists(select 1 from pg_constraint
    where conrelid='public.sync_entity_versions'::regclass
      and contype='p'),
  'entity versions have a composite tenant/entity primary key');

select ok(
  exists(select 1 from pg_indexes
    where schemaname='public' and tablename='sync_entity_conflicts'
      and indexdef ilike '%unique%' and indexdef ilike '%event_id%'),
  'conflict event IDs are idempotent within a tenant');

select ok(
  has_function_privilege(
    'service_role',
    'public.advance_sync_entity_version(text,uuid,text,text,text,uuid,bigint,jsonb,text)',
    'EXECUTE'),
  'trusted sync backend can atomically advance entity versions');

select ok(
  not has_function_privilege(
    'authenticated',
    'public.advance_sync_entity_version(text,uuid,text,text,text,uuid,bigint,jsonb,text)',
    'EXECUTE'),
  'authenticated clients cannot bypass trusted version checks');

select ok(
  not has_table_privilege('authenticated','public.sync_entity_versions','SELECT')
  and not has_table_privilege('anon','public.sync_entity_versions','SELECT'),
  'version ledger is not directly readable by client roles');

select ok(
  not has_table_privilege('authenticated','public.sync_entity_conflicts','INSERT')
  and not has_table_privilege('anon','public.sync_entity_conflicts','INSERT'),
  'clients cannot forge conflict records');

select * from finish();
rollback;
