begin;
select plan(5);
select has_table('public','web_pos_event_packages','Event packages table exists');
select ok((select relrowsecurity from pg_class where oid='public.web_pos_event_packages'::regclass),'Event packages enable RLS');
select ok(not has_table_privilege('authenticated','public.web_pos_event_packages','SELECT'),'Authenticated direct table access is denied');
select ok(exists(select 1 from pg_indexes where schemaname='public' and indexname='web_pos_event_packages_tenant_name_active_idx'),'Active package names are unique per tenant');
select ok(exists(select 1 from information_schema.check_constraints where constraint_schema='public' and check_clause ilike '%max_guests%' and check_clause ilike '%min_guests%'),'Package guest range is constrained');
select * from finish();
rollback;
