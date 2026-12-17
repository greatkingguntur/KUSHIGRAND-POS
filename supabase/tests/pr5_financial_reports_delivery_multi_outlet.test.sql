-- PR5 schema and tenant-isolation regression checks.
begin;

do $$
begin
 if to_regclass('public.restaurant_outlets') is null then raise exception 'restaurant_outlets missing'; end if;
 if to_regclass('public.restaurant_outlet_members') is null then raise exception 'restaurant_outlet_members missing'; end if;
 if to_regclass('public.billing_delivery_channels') is null then raise exception 'billing_delivery_channels missing'; end if;
 if to_regclass('public.billing_delivery_settlements') is null then raise exception 'billing_delivery_settlements missing'; end if;
 if to_regclass('public.billing_report_exports') is null then raise exception 'billing_report_exports missing'; end if;
 if to_regclass('public.billing_delivery_channel_profitability') is null then raise exception 'delivery profitability view missing'; end if;
 if to_regclass('public.billing_cashier_shift_performance') is null then raise exception 'cashier performance view missing'; end if;
 if not exists(select 1 from information_schema.columns where table_schema='public' and table_name='restaurant_orders' and column_name='outlet_id') then
  raise exception 'restaurant_orders outlet attribution missing';
 end if;
 if not exists(select 1 from pg_proc where pronamespace='public'::regnamespace and proname='next_billing_outlet_invoice_number') then
  raise exception 'outlet invoice counter RPC missing';
 end if;
 if not exists(select 1 from pg_proc where pronamespace='public'::regnamespace and proname='has_outlet_access') then
  raise exception 'outlet access predicate missing';
 end if;
end $$;

rollback;
