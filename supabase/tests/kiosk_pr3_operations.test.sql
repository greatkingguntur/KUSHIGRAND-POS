begin;
select plan(14);

select ok(to_regclass('public.kiosk_terminal_registry') is not null,
  'kiosk terminal registry exists');
select ok(to_regclass('public.kiosk_operational_events') is not null,
  'kiosk operational audit ledger exists');
select ok(exists(select 1 from information_schema.columns
  where table_schema='public' and table_name='kiosk_outlet_settings' and column_name='is_enabled')
  and exists(select 1 from information_schema.columns
  where table_schema='public' and table_name='kiosk_outlet_settings' and column_name='maintenance_mode'),
  'outlet availability and maintenance controls are persisted');
select ok((select relrowsecurity from pg_class where oid='public.kiosk_terminal_registry'::regclass),
  'terminal registry has row level security enabled');
select ok((select relrowsecurity from pg_class where oid='public.kiosk_operational_events'::regclass),
  'operational audit ledger has row level security enabled');
select ok(has_function_privilege('authenticated',
  'public.set_kiosk_outlet_availability(uuid,text,boolean,boolean)','EXECUTE')
  and has_function_privilege('authenticated',
  'public.upsert_kiosk_terminal(uuid,text,text,text,boolean,boolean)','EXECUTE'),
  'authenticated owner/manager kiosk controls and heartbeat RPCs are granted');
select ok(has_function_privilege('authenticated',
  'public.get_kiosk_terminal_status(uuid)','EXECUTE')
  and has_function_privilege('authenticated',
  'public.record_kiosk_operational_event(uuid,text,text,text,text,uuid,jsonb)','EXECUTE'),
  'authenticated terminal status and audit RPCs are granted');
select ok(not has_function_privilege('anon',
  'public.upsert_kiosk_terminal(uuid,text,text,text,boolean,boolean)','EXECUTE')
  and not has_function_privilege('anon',
  'public.record_kiosk_operational_event(uuid,text,text,text,text,uuid,jsonb)','EXECUTE'),
  'anonymous users cannot register terminals or write kiosk audit events');
select ok(position('has_restaurant_role' in pg_get_functiondef(
  'public.upsert_kiosk_terminal(uuid,text,text,text,boolean,boolean)'::regprocedure)) > 0
  and position('has_restaurant_role' in pg_get_functiondef(
  'public.get_kiosk_terminal_status(uuid)'::regprocedure)) > 0,
  'terminal heartbeat and status reads enforce tenant membership');
select ok(exists(select 1 from pg_indexes
  where schemaname='public' and indexname='kiosk_terminal_registry_outlet_seen_idx')
  and exists(select 1 from pg_indexes
  where schemaname='public' and indexname='kiosk_operational_events_restaurant_time_idx'),
  'terminal and audit queries have tenant/time indexes');

select ok(has_function_privilege('authenticated',
  'public.get_kiosk_customer_order_status(uuid,uuid)','EXECUTE')
  and not has_function_privilege('anon',
  'public.get_kiosk_customer_order_status(uuid,uuid)','EXECUTE'),
  'customer kiosk status RPC is authenticated-only');

select ok(exists(select 1 from pg_trigger
  where tgrelid='public.kiosk_order_tokens'::regclass
    and tgname='kiosk_order_token_cloud_change' and not tgisinternal)
  and position('kiosk_order_token' in pg_get_functiondef(
    'public.publish_kiosk_order_token_change()'::regprocedure)) > 0,
  'token allocation is broadcast to other POS terminals through the cloud change feed');

select ok(has_function_privilege('authenticated',
  'public.get_kiosk_outlet_availability(uuid,text)','EXECUTE')
  and not has_function_privilege('anon',
  'public.get_kiosk_outlet_availability(uuid,text)','EXECUTE'),
  'central outlet availability is authenticated-only');

select ok(exists(select 1 from information_schema.columns
  where table_schema='public' and table_name='kiosk_terminal_registry' and column_name='orders_total')
  and exists(select 1 from information_schema.columns
  where table_schema='public' and table_name='kiosk_terminal_registry' and column_name='sales_total_paise')
  and exists(select 1 from information_schema.columns
  where table_schema='public' and table_name='kiosk_terminal_registry' and column_name='failed_checkouts_total')
  and exists(select 1 from information_schema.columns
  where table_schema='public' and table_name='kiosk_terminal_registry' and column_name='abandoned_sessions_total'),
  'per-terminal order, sales, failed checkout and abandonment metrics are persisted');

select * from finish();
rollback;
