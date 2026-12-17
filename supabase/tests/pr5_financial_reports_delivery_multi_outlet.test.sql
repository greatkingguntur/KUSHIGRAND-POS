-- PR5 schema and tenant-isolation regression checks.
begin;
select plan(11);

select has_table('public','restaurant_outlets','outlet registry exists');
select has_table('public','restaurant_outlet_members','outlet membership assignments exist');
select has_table('public','billing_outlet_invoice_counters','outlet invoice counters exist');
select has_table('public','billing_delivery_channels','delivery channel configuration exists');
select has_table('public','billing_delivery_settlements','delivery settlement ledger exists');
select has_table('public','billing_report_exports','report export queue exists');
select has_view('public','billing_delivery_channel_profitability','delivery channel profitability view exists');
select has_view('public','billing_cashier_shift_performance','cashier shift performance view exists');
select ok(
 exists(select 1 from information_schema.columns where table_schema='public' and table_name='restaurant_orders' and column_name='outlet_id'),
 'orders support outlet attribution'
);
select ok(
 has_function_privilege('authenticated','public.next_billing_outlet_invoice_number(uuid,uuid,text)','EXECUTE'),
 'authenticated outlet staff can request a guarded outlet invoice number'
);
select ok(
 has_function_privilege('authenticated','public.has_outlet_access(uuid,uuid)','EXECUTE'),
 'authenticated users can evaluate outlet access through the guarded predicate'
);

select * from finish();
rollback;
