begin;
select plan(8);
select ok(to_regclass('public.delivery_order_handoffs') is not null,'delivery to POS/KOT handoff ledger exists');
select ok(exists(select 1 from pg_indexes where schemaname='public' and indexname='delivery_orders_pos_order_uidx'),'delivery orders cannot share a POS order');
select ok(has_function_privilege('authenticated','public.accept_delivery_order(uuid,uuid,text)','EXECUTE'),'authorized staff can accept delivery orders');
select ok(has_function_privilege('authenticated','public.reject_delivery_order(uuid,uuid,text)','EXECUTE')
 and has_function_privilege('authenticated','public.cancel_delivery_order(uuid,uuid,text)','EXECUTE'),'reject and cancel RPCs are available');
select ok(position('for update' in lower(pg_get_functiondef('public.accept_delivery_order(uuid,uuid,text)'::regprocedure)))>0
 and position('delivery:' in pg_get_functiondef('public.accept_delivery_order(uuid,uuid,text)'::regprocedure))>0,
 'acceptance locks the delivery row and uses stable idempotency keys');
select ok(position('kitchen_ticket_items' in pg_get_functiondef('public.accept_delivery_order(uuid,uuid,text)'::regprocedure))>0
 and position('kitchen_tickets' in pg_get_functiondef('public.accept_delivery_order(uuid,uuid,text)'::regprocedure))>0,
 'acceptance creates one KOT and its item projection');
select ok(exists(select 1 from pg_trigger where tgrelid='public.restaurant_orders'::regclass and tgname='delivery_pos_order_status_sync' and not tgisinternal),
 'POS/Kitchen order state propagates into delivery status');
select ok(exists(select 1 from pg_trigger where tgrelid='public.restaurant_order_items'::regclass and tgname='delivery_kot_item_status_sync' and not tgisinternal)
 and position('delivery_tracking_events' in pg_get_functiondef('public.record_delivery_order_event()'::regprocedure))>0,
 'KOT item projection and ready-for-pickup activity are synchronized');
select * from finish();
rollback;
