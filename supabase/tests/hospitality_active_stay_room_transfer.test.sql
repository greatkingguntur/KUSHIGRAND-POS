begin;
select plan(5);
select has_function('public','hospitality_change_stay_room',array['uuid','uuid','uuid','uuid'],'Trusted room-transfer RPC exists');
select ok(has_function_privilege('service_role','public.hospitality_change_stay_room(uuid,uuid,uuid,uuid)','EXECUTE'),'Service role can execute room transfer');
select ok(not has_function_privilege('authenticated','public.hospitality_change_stay_room(uuid,uuid,uuid,uuid)','EXECUTE'),'Authenticated clients cannot call room transfer RPC directly');
select ok(exists(select 1 from pg_constraint where conrelid='public.hospitality_stay_events'::regclass and conname='hospitality_stay_events_event_type_check') or exists(select 1 from pg_constraint where conrelid='public.hospitality_stay_events'::regclass and pg_get_constraintdef(oid) ilike '%room_changed%'),'Stay audit schema supports room transfer events');
select ok(exists(select 1 from pg_indexes where schemaname='public' and indexname='hospitality_one_active_stay_per_room_idx'),'One active stay per room remains enforced');
select * from finish();
rollback;
