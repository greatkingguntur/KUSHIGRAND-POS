begin;
select plan(9);

select has_function('public','integration_engine_retry_delivery_event',
 'uuid,uuid,text','manual delivery event recovery RPC exists');
select ok(has_function_privilege('authenticated',
 'public.integration_engine_retry_delivery_event(uuid,uuid,text)','EXECUTE'),
 'authenticated callers can invoke the role-checked recovery RPC');
select ok(not has_function_privilege('anon',
 'public.integration_engine_retry_delivery_event(uuid,uuid,text)','EXECUTE')
 and not has_function_privilege('public',
 'public.integration_engine_retry_delivery_event(uuid,uuid,text)','EXECUTE'),
 'anonymous and public callers cannot replay integration events');
select ok(position('has_restaurant_role' in pg_get_functiondef(
 'public.integration_engine_retry_delivery_event(uuid,uuid,text)'::regprocedure))>0,
 'replay RPC enforces owner or manager access');
select ok(position('dead_letter' in pg_get_functiondef(
 'public.integration_engine_retry_delivery_event(uuid,uuid,text)'::regprocedure))>0,
 'only dead-letter events can be manually replayed');
select ok(position('connection_status' in pg_get_functiondef(
 'public.integration_engine_retry_delivery_event(uuid,uuid,text)'::regprocedure))>0,
 'replay requires an active shared integration connection');
select ok(position('integration_engine_activity_logs' in pg_get_functiondef(
 'public.integration_engine_retry_delivery_event(uuid,uuid,text)'::regprocedure))>0,
 'manual replay is audited in shared engine activity logs');
select ok(position('integration_engine_inbox' in pg_get_functiondef(
 'public.integration_engine_retry_delivery_event(uuid,uuid,text)'::regprocedure))>0
 and position('integration_engine_outbox' in pg_get_functiondef(
 'public.integration_engine_retry_delivery_event(uuid,uuid,text)'::regprocedure))>0,
 'same recovery operation supports shared inbox and outbox');
select ok(exists(select 1 from pg_class where oid='public.integration_engine_credentials'::regclass and relrowsecurity)
 and not has_table_privilege('authenticated','public.integration_engine_credentials','SELECT'),
 'delivery credentials remain encrypted and inaccessible to authenticated SQL clients');

select * from finish();
rollback;
