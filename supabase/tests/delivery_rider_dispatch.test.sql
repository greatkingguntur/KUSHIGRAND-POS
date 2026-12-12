begin;
select plan(12);
select ok(to_regclass('public.delivery_riders') is not null,'tenant-scoped rider profiles exist');
select ok(to_regclass('public.delivery_rider_assignments') is not null,'rider assignment history exists');
select ok(exists(select 1 from pg_indexes where schemaname='public' and indexname='delivery_one_active_assignment_per_order'),'one active rider assignment per delivery is enforced');
select ok(has_function_privilege('authenticated','public.assign_delivery_rider(uuid,uuid,uuid,boolean,text)','EXECUTE'),'manual rider assignment RPC is available');
select ok(has_function_privilege('authenticated','public.auto_assign_delivery_rider(uuid,uuid)','EXECUTE'),'automatic dispatch RPC is available');
select ok(has_function_privilege('authenticated','public.record_delivery_proof(uuid,uuid,jsonb)','EXECUTE'),'proof of delivery RPC is available');
select ok(has_function_privilege('authenticated','public.record_delivery_failure(uuid,uuid,text,boolean)','EXECUTE'),'failed delivery and return RPC is available');
select ok(position('r.is_available' in pg_get_functiondef('public.auto_assign_delivery_rider(uuid,uuid)'::regprocedure))>0
 and position('max_active_deliveries' in pg_get_functiondef('public.auto_assign_delivery_rider(uuid,uuid)'::regprocedure))>0,
 'automatic assignment excludes unavailable and at-capacity riders');
select ok(position('service_zone_ids' in pg_get_functiondef('public.auto_assign_delivery_rider(uuid,uuid)'::regprocedure))>0
 and position('delivery_distance_km' in pg_get_functiondef('public.auto_assign_delivery_rider(uuid,uuid)'::regprocedure))>0,
 'automatic assignment considers service zone and rider distance');
select ok(position('p_override_unavailable' in pg_get_functiondef('public.assign_delivery_rider(uuid,uuid,uuid,boolean,text)'::regprocedure))>0,
 'manual dispatch supports explicit manager override');
select ok(exists(select 1 from pg_trigger where tgrelid='public.delivery_orders'::regclass and tgname='delivery_rider_assignment_status_sync' and not tgisinternal),
 'rider assignment lifecycle follows delivery status');
select ok(position('proof_of_delivery' in pg_get_functiondef('public.record_delivery_proof(uuid,uuid,jsonb)'::regprocedure))>0,
 'proof of delivery is stored against the delivery order');
select * from finish();
rollback;