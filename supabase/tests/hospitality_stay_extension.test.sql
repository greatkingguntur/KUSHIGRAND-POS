begin;
select plan(4);
select has_function('public','hospitality_extend_stay',array['uuid','uuid','timestamptz','uuid'],'Trusted stay extension RPC exists');
select ok(has_function_privilege('service_role','public.hospitality_extend_stay(uuid,uuid,timestamptz,uuid)','EXECUTE'),'Service role can execute stay extension');
select ok(not has_function_privilege('authenticated','public.hospitality_extend_stay(uuid,uuid,timestamptz,uuid)','EXECUTE'),'Authenticated clients cannot call stay extension RPC directly');
select ok(exists(select 1 from pg_constraint where conrelid='public.hospitality_stay_events'::regclass and pg_get_constraintdef(oid) ilike '%stay_extended%'),'Stay audit schema supports extension events');
select * from finish();
rollback;
