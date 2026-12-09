begin;
select plan(3);
select ok(not has_function_privilege('authenticated','public.set_restaurant_platform_status(uuid,uuid,text,text)','EXECUTE'),'restaurant status changes are not client callable');
select ok(has_function_privilege('service_role','public.set_restaurant_platform_status(uuid,uuid,text,text)','EXECUTE'),'trusted backend can change restaurant status');
select ok((select relrowsecurity from pg_class where oid='public.platform_audit_events'::regclass),'platform audit events have RLS enabled');
select * from finish();
rollback;
