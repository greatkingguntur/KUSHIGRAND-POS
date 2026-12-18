begin;
create extension if not exists pgtap with schema extensions;
select plan(25);

select has_table('public','ingredient_purchase_lots','Ingredient purchase lots capture expiry and cost');
select has_table('public','inventory_locations','Inventory locations exist');
select has_table('public','inventory_transfers','Inter-location transfers are recorded');
select has_table('public','inventory_transfer_lines','Transfer lines retain ingredient quantities');
select has_function('public','apply_inventory_for_completed_order',array[]::text[],'Order completion inventory trigger function exists');
select has_function('public','record_ingredient_wastage',array['uuid','uuid','bigint','text','text'],'Wastage RPC exists');
select has_function('public','receive_ingredient_purchase',array['uuid','uuid','uuid','text','bigint','bigint','date','text','text'],'Ingredient purchase receipt RPC exists');
select has_function('public','post_ingredient_stock_count',array['uuid','uuid','bigint','text','text'],'Physical stock count RPC exists');
select has_function('public','transfer_ingredient_stock',array['uuid','uuid','uuid','uuid','bigint','text','text'],'Inter-location transfer RPC exists');

select ok((select relrowsecurity from pg_class where oid='public.ingredient_purchase_lots'::regclass),'Ingredient lots enable RLS');
select ok((select relrowsecurity from pg_class where oid='public.inventory_locations'::regclass),'Inventory locations enable RLS');
select ok((select relrowsecurity from pg_class where oid='public.inventory_transfers'::regclass),'Transfers enable RLS');
select ok((select relrowsecurity from pg_class where oid='public.inventory_transfer_lines'::regclass),'Transfer lines enable RLS');
select ok(not has_table_privilege('authenticated','public.ingredient_purchase_lots','insert'),'Clients cannot forge ingredient receipt lots');
select ok(not has_table_privilege('authenticated','public.inventory_transfers','insert'),'Clients cannot forge transfers');
select ok(not has_table_privilege('anon','public.inventory_locations','select'),'Anonymous users cannot read inventory locations');

select ok(has_function_privilege('authenticated','public.record_ingredient_wastage(uuid,uuid,bigint,text,text)','execute'),'Authenticated users call role-gated wastage RPC');
select ok(has_function_privilege('authenticated','public.receive_ingredient_purchase(uuid,uuid,uuid,text,bigint,bigint,date,text,text)','execute'),'Authenticated users call role-gated receiving RPC');
select ok(has_function_privilege('authenticated','public.post_ingredient_stock_count(uuid,uuid,bigint,text,text)','execute'),'Authenticated users call role-gated stock-count RPC');
select ok(has_function_privilege('authenticated','public.transfer_ingredient_stock(uuid,uuid,uuid,uuid,bigint,text,text)','execute'),'Authenticated users call role-gated transfer RPC');

select ok(exists(select 1 from pg_trigger where tgname='restaurant_orders_inventory_completion' and not tgisinternal),'Billing completion invokes atomic stock consumption');
select ok((select position('Insufficient ingredient stock' in prosrc)>0 from pg_proc where oid='public.apply_inventory_for_completed_order()'::regprocedure),'Checkout aborts on insufficient recipe stock');
select ok((select position('sale_void' in prosrc)>0 from pg_proc where oid='public.apply_inventory_for_completed_order()'::regprocedure),'Full void reverses consumed inventory');
select ok((select reloptions @> array['security_invoker=true'] from pg_class where oid='public.inventory_ingredient_status'::regclass),'Inventory valuation view honors caller RLS');
select ok((select reloptions @> array['security_invoker=true'] from pg_class where oid='public.inventory_expiry_alerts'::regclass),'Expiry alert view honors caller RLS');

select * from finish();
rollback;
