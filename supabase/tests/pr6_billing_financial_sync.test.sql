begin;
create extension if not exists pgtap with schema extensions;
select plan(34);

select has_table('public','restaurant_split_bills','Restaurant split bills are stored in the cloud');
select has_table('public','restaurant_split_bill_items','Split bill item allocations are stored');
select has_table('public','restaurant_receipt_prints','Receipt print history is stored');
select has_table('public','restaurant_cash_drawer_sessions','Restaurant cash drawer sessions exist');
select has_table('public','restaurant_cash_drawer_movements','Restaurant cash movements exist');
select has_table('public','restaurant_credit_notes','Restaurant credit notes exist');
select has_column('public','payment_transactions','split_bill_id','Payments link to split bills');

select has_function('public','apply_sync_canonical_entity',array['uuid','uuid','text','text','text','jsonb'],'Canonical sync writer accepts financial event types');
select has_function('public','complete_billing_checkout',array['uuid','uuid','integer','text','numeric','jsonb','text'],'Checkout RPC remains available with service-charge-aware total');
select has_function('public','open_restaurant_cash_drawer',array['uuid','text','bigint'],'Open restaurant cash drawer RPC exists');
select has_function('public','record_restaurant_cash_drawer_movement',array['uuid','uuid','text','bigint','text','text','text'],'Cash movement RPC exists');
select has_function('public','close_restaurant_cash_drawer',array['uuid','uuid','bigint','text'],'Close and reconcile cash drawer RPC exists');
select has_function('public','issue_restaurant_credit_note',array['uuid','uuid','text','text'],'Issue credit note RPC exists');

select ok((select relrowsecurity from pg_class where oid='public.restaurant_split_bills'::regclass),'Split bills enable RLS');
select ok((select relrowsecurity from pg_class where oid='public.restaurant_split_bill_items'::regclass),'Split bill items enable RLS');
select ok((select relrowsecurity from pg_class where oid='public.restaurant_receipt_prints'::regclass),'Receipt history enables RLS');
select ok((select relrowsecurity from pg_class where oid='public.restaurant_cash_drawer_sessions'::regclass),'Cash drawer sessions enable RLS');
select ok((select relrowsecurity from pg_class where oid='public.restaurant_cash_drawer_movements'::regclass),'Cash drawer movements enable RLS');
select ok((select relrowsecurity from pg_class where oid='public.restaurant_credit_notes'::regclass),'Credit notes enable RLS');

select ok(not has_table_privilege('authenticated','public.restaurant_split_bills','insert'),'Clients cannot insert split bills directly');
select ok(not has_table_privilege('authenticated','public.restaurant_split_bill_items','insert'),'Clients cannot insert split items directly');
select ok(not has_table_privilege('authenticated','public.restaurant_receipt_prints','insert'),'Clients cannot forge receipt history');
select ok(not has_table_privilege('authenticated','public.restaurant_cash_drawer_sessions','insert'),'Clients cannot open drawers directly');
select ok(not has_table_privilege('authenticated','public.restaurant_cash_drawer_sessions','update'),'Clients cannot alter drawer reconciliation');
select ok(not has_table_privilege('authenticated','public.restaurant_cash_drawer_movements','insert'),'Clients cannot forge cash movements');
select ok(not has_table_privilege('authenticated','public.restaurant_credit_notes','insert'),'Clients cannot forge credit notes');

select ok(has_function_privilege('authenticated','public.open_restaurant_cash_drawer(uuid,text,bigint)','execute'),'Authenticated clients use role-gated drawer opening');
select ok(has_function_privilege('authenticated','public.record_restaurant_cash_drawer_movement(uuid,uuid,text,bigint,text,text,text)','execute'),'Authenticated clients use role-gated movement RPC');
select ok(has_function_privilege('authenticated','public.close_restaurant_cash_drawer(uuid,uuid,bigint,text)','execute'),'Authenticated clients use role-gated reconciliation');
select ok(has_function_privilege('authenticated','public.issue_restaurant_credit_note(uuid,uuid,text,text)','execute'),'Authenticated clients use role-gated credit note RPC');

select ok(exists(select 1 from pg_indexes where schemaname='public' and indexname='restaurant_cash_drawer_one_open_per_restaurant'),'Only one open restaurant drawer per tenant');
select ok(exists(select 1 from pg_indexes where schemaname='public' and indexname='restaurant_split_bills_order_idx'),'Split bills can be queried by order');
select ok(exists(select 1 from pg_indexes where schemaname='public' and indexname='restaurant_credit_notes_order_idx'),'Credit notes can be queried by order');
select ok(
  position('v_service' in regexp_replace(pg_get_functiondef('public.complete_billing_checkout(uuid,uuid,integer,text,numeric,jsonb,text)'::regprocedure),'[[:space:]]','','g'))>0
  and position('service_charge_paise' in regexp_replace(pg_get_functiondef('public.complete_billing_checkout(uuid,uuid,integer,text,numeric,jsonb,text)'::regprocedure),'[[:space:]]','','g'))>0
  and position('v_taxable+v_tax' in regexp_replace(pg_get_functiondef('public.complete_billing_checkout(uuid,uuid,integer,text,numeric,jsonb,text)'::regprocedure),'[[:space:]]','','g'))>0,
  'Checkout total includes the service charge');

select * from finish();
rollback;
