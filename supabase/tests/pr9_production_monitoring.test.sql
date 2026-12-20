begin;
select plan(7);
select has_table('public','production_diagnostic_events','production diagnostic event table exists');
select ok((select relrowsecurity from pg_class where oid='public.production_diagnostic_events'::regclass),'diagnostic events enforce RLS');
select ok(not has_table_privilege('anon','public.production_diagnostic_events','INSERT')
 and not has_table_privilege('authenticated','public.production_diagnostic_events','INSERT'),
 'clients cannot forge diagnostic events');
select has_function('public','production_health_snapshot',array['uuid','integer']);
select ok(not has_function_privilege('anon','public.production_health_snapshot(uuid,integer)','execute'),
 'anonymous callers cannot read health snapshots');
select ok(has_function_privilege('authenticated','public.production_health_snapshot(uuid,integer)','execute'),
 'authenticated calls are guarded by tenant role checks');
select ok(position('has_restaurant_role' in pg_get_functiondef(
 'public.production_health_snapshot(uuid,integer)'::regprocedure))>0,
 'health snapshot requires owner or manager');
select * from finish();
rollback;
