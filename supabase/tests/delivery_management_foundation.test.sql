begin;
select plan(7);

select ok(
  to_regclass('public.delivery_orders') is not null
  and to_regclass('public.delivery_order_items') is not null
  and to_regclass('public.delivery_zones') is not null
  and to_regclass('public.delivery_tracking_events') is not null
  and to_regclass('public.delivery_partner_connections') is not null,
  'delivery foundation tables exist'
);

select ok(
  (select count(*)=5 from pg_class
    where relnamespace='public'::regnamespace
      and relname in ('delivery_orders','delivery_order_items','delivery_zones','delivery_tracking_events','delivery_partner_connections')
      and relrowsecurity),
  'all delivery tables enable row-level security'
);

select ok(
  exists(select 1 from pg_policies where schemaname='public' and tablename='delivery_orders' and policyname='delivery_orders_read_members')
  and exists(select 1 from pg_policies where schemaname='public' and tablename='delivery_zones' and policyname='delivery_zones_manage_admins')
  and exists(select 1 from pg_policies where schemaname='public' and tablename='delivery_partner_connections' and policyname='delivery_partners_manage_admins'),
  'tenant read and administrator management policies exist'
);

select ok(
  not has_table_privilege('authenticated','public.delivery_orders','INSERT')
  and not has_table_privilege('authenticated','public.delivery_orders','UPDATE')
  and not has_table_privilege('authenticated','public.delivery_tracking_events','INSERT'),
  'order writes and audit writes are restricted to audited RPCs and triggers'
);

select ok(
  has_function_privilege('authenticated','public.create_delivery_order(uuid,uuid,text,text,text,text,jsonb,text,text,text,integer,integer,integer,jsonb)','EXECUTE')
  and has_function_privilege('authenticated','public.transition_delivery_order(uuid,uuid,text,text)','EXECUTE'),
  'authenticated service team can execute delivery RPCs'
);

select ok(
  position('invalid_delivery_status_transition' in pg_get_functiondef('public.transition_delivery_order(uuid,uuid,text,text)'::regprocedure))>0
  and position('for update' in lower(pg_get_functiondef('public.transition_delivery_order(uuid,uuid,text,text)'::regprocedure)))>0,
  'delivery status changes are validated under a row lock'
);

select ok(
  position('delivery_address_outside_service_area' in pg_get_functiondef('public.create_delivery_order(uuid,uuid,text,text,text,text,jsonb,text,text,text,integer,integer,integer,jsonb)'::regprocedure))>0
  and position('delivery_minimum_order_not_met' in pg_get_functiondef('public.create_delivery_order(uuid,uuid,text,text,text,text,jsonb,text,text,text,integer,integer,integer,jsonb)'::regprocedure))>0
  and position('delivery_items_subtotal_mismatch' in pg_get_functiondef('public.create_delivery_order(uuid,uuid,text,text,text,text,jsonb,text,text,text,integer,integer,integer,jsonb)'::regprocedure))>0
  and exists(select 1 from pg_trigger where tgrelid='public.delivery_orders'::regclass and tgname='delivery_order_audit_trigger' and not tgisinternal),
  'serviceability, minimum order, subtotal reconciliation and audit trigger are enforced'
);

select * from finish();
rollback;
