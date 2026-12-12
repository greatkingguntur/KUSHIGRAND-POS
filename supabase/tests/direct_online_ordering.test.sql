begin;
select plan(17);
select ok(to_regclass('public.direct_order_payment_attempts') is not null,'Direct payment attempt ledger exists');
select ok((select relrowsecurity from pg_class where oid='public.direct_order_payment_attempts'::regclass),'Payment attempts enable RLS');
select ok(not has_table_privilege('anon','public.delivery_orders','SELECT')
 and not has_table_privilege('anon','public.delivery_orders','INSERT')
 and not has_table_privilege('anon','public.direct_order_payment_attempts','SELECT'),
 'Anonymous customers cannot query or mutate tenant order/payment tables directly');
select ok(has_function_privilege('anon','public.get_direct_order_menu(uuid)','EXECUTE')
 and has_function_privilege('anon','public.create_direct_order(uuid,uuid,text,text,text,jsonb,text,jsonb,text,text)','EXECUTE')
 and has_function_privilege('anon','public.get_direct_order_tracking(text)','EXECUTE'),
 'Public storefront uses narrowly scoped RPC endpoints');
select ok(position('is_available' in pg_get_functiondef('public.get_direct_order_menu(uuid)'::regprocedure))>0
 and position('menu_option_groups' in pg_get_functiondef('public.get_direct_order_menu(uuid)'::regprocedure))>0,
 'Public menu exposes only available items and active customization groups');
select ok(position('for share' in lower(pg_get_functiondef('public.create_direct_order(uuid,uuid,text,text,text,jsonb,text,jsonb,text,text)'::regprocedure)))>0
 and position('tax_rate_basis_points' in pg_get_functiondef('public.create_direct_order(uuid,uuid,text,text,text,jsonb,text,jsonb,text,text)'::regprocedure))>0,
 'Checkout locks live menu rows and calculates tax from server catalogue prices');
select ok(position('pg_advisory_xact_lock' in pg_get_functiondef('public.create_direct_order(uuid,uuid,text,text,text,jsonb,text,jsonb,text,text)'::regprocedure))>0
 and exists(select 1 from pg_indexes where schemaname='public' and indexname='delivery_orders_direct_idempotency_uidx'),
 'Direct checkout serializes and uniquely constrains customer idempotency keys');
select ok(position('menu_option_groups' in pg_get_functiondef('public.create_direct_order(uuid,uuid,text,text,text,jsonb,text,jsonb,text,text)'::regprocedure))>0
 and position('direct_order_option_unavailable' in pg_get_functiondef('public.create_direct_order(uuid,uuid,text,text,text,jsonb,text,jsonb,text,text)'::regprocedure))>0,
 'Server validates variants, add-ons and option-group requirements');
select ok(position('customer_tracking_token_hash' in pg_get_functiondef('public.create_direct_order(uuid,uuid,text,text,text,jsonb,text,jsonb,text,text)'::regprocedure))>0
 and position('extensions.digest' in pg_get_functiondef('public.get_direct_order_tracking(text)'::regprocedure))>0,
 'Tracking uses a hashed high-entropy bearer token');
select ok(position('delivery_order_items' in pg_get_functiondef('public.create_direct_order(uuid,uuid,text,text,text,jsonb,text,jsonb,text,text)'::regprocedure))>0
 and position('customizations' in pg_get_functiondef('public.create_direct_order(uuid,uuid,text,text,text,jsonb,text,jsonb,text,text)'::regprocedure))>0,
 'Order lines persist customization snapshots for downstream POS/KOT handoff');
select ok(exists(select 1 from pg_indexes where schemaname='public' and indexname='direct_payment_provider_payment_uidx')
 and exists(select 1 from pg_indexes where schemaname='public' and indexname='direct_payment_provider_order_uidx'),
 'Provider payment and order identifiers are unique');
select ok(position('payment_status' in pg_get_functiondef('public.create_direct_order(uuid,uuid,text,text,text,jsonb,text,jsonb,text,text)'::regprocedure))>0
 and to_regprocedure('public.record_delivery_payment(uuid,uuid,text,text,text,bigint,text,text,text,text,jsonb)') is not null,
 'Checkout has a payment state and reuses the existing delivery payment ledger');
select ok(has_function_privilege('anon','public.cancel_direct_order_by_token(text,text)','EXECUTE')
 and has_function_privilege('anon','public.get_direct_order_refund_context(text)','EXECUTE'),
 'customer cancellation and refund context require the opaque tracking token');
select ok(position('status not in' in pg_get_functiondef('public.cancel_direct_order_by_token(text,text)'::regprocedure))>0
 and position('payment_status' in pg_get_functiondef('public.get_direct_order_refund_context(text)'::regprocedure))>0,
 'cancellation is status-gated and refund context is token-scoped');
select ok(exists(select 1 from pg_trigger where tgrelid='public.restaurant_order_items'::regclass
 and tgname='direct_delivery_customization_pos_projection' and not tgisinternal)
 and position('customizations' in pg_get_functiondef('public.copy_direct_delivery_customizations_to_pos()'::regprocedure))>0,
 'selected add-ons and variants are projected into Billing POS/Kitchen item snapshots');
select ok(to_regclass('public.direct_order_inventory_movements') is not null
 and exists(select 1 from pg_trigger where tgrelid='public.delivery_orders'::regclass
  and tgname='direct_order_inventory_delivery_consumption' and not tgisinternal)
 and position('recipe_components' in pg_get_functiondef('public.consume_direct_order_inventory_on_delivery()'::regprocedure))>0,
 'delivery completion records idempotent menu and ingredient inventory consumption');
select ok(exists(select 1 from pg_trigger where tgrelid='public.delivery_orders'::regclass
 and tgname='direct_order_verified_payment_gate' and not tgisinternal)
 and position('direct_online_payment_not_verified' in pg_get_functiondef('public.guard_direct_order_payment_before_acceptance()'::regprocedure))>0,
 'online payment must be captured before restaurant acceptance and Kitchen KOT handoff');
select * from finish();
rollback;