begin;
select plan(9);
select has_table('public','online_menu_availability','marketplace availability state exists');
select ok((select relrowsecurity from pg_class where oid='public.online_menu_availability'::regclass),'availability state enforces RLS');
select ok(has_function_privilege('authenticated','public.request_online_menu_availability(uuid,uuid,boolean)','EXECUTE'),'authenticated callers can use guarded availability RPC');
select ok(not has_function_privilege('anon','public.request_online_menu_availability(uuid,uuid,boolean)','EXECUTE'),'anonymous callers cannot change marketplace availability');
select ok((select prosecdef from pg_proc where oid='public.request_online_menu_availability(uuid,uuid,boolean)'::regprocedure),'availability RPC uses controlled security-definer execution');
select ok(exists(select 1 from pg_trigger where tgname='online_menu_availability_outbox_result' and not tgisinternal),'outbox result updates confirmed availability state');
select ok(exists(select 1 from pg_constraint where conrelid='public.online_menu_availability'::regclass and contype='u'),'one availability state exists per mapped item and restaurant');
select ok(exists(select 1 from pg_indexes where schemaname='public' and indexname='online_menu_availability_status_idx'),'availability sync state is indexed');
select ok((select is_nullable='YES' from information_schema.columns where table_schema='public' and table_name='online_order_outbox' and column_name='order_id'),
 'outbox supports commands that are not attached to a customer order');
select * from finish();
rollback;
