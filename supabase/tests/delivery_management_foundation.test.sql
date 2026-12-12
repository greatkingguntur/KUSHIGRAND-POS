-- DM-PR1 schema, lifecycle, and tenant-security smoke assertions.
do $$
declare
  v_definition text;
  v_count integer;
begin
  if to_regclass('public.delivery_orders') is null
     or to_regclass('public.delivery_order_items') is null
     or to_regclass('public.delivery_zones') is null
     or to_regclass('public.delivery_tracking_events') is null
     or to_regclass('public.delivery_partner_connections') is null then
    raise exception 'DM-PR1 delivery tables are incomplete';
  end if;

  if not exists(select 1 from pg_policies where schemaname='public' and tablename='delivery_orders' and policyname='delivery_orders_read_members')
     or not exists(select 1 from pg_policies where schemaname='public' and tablename='delivery_zones' and policyname='delivery_zones_manage_admins')
     or not exists(select 1 from pg_policies where schemaname='public' and tablename='delivery_partner_connections' and policyname='delivery_partners_manage_admins') then
    raise exception 'DM-PR1 tenant or administrator RLS policies are missing';
  end if;

  if has_table_privilege('authenticated','public.delivery_orders','INSERT')
     or has_table_privilege('authenticated','public.delivery_orders','UPDATE')
     or has_table_privilege('authenticated','public.delivery_tracking_events','INSERT') then
    raise exception 'Authenticated users must use audited delivery RPCs for order writes';
  end if;

  if not has_function_privilege('authenticated','public.create_delivery_order(uuid,uuid,text,text,text,text,jsonb,text,text,text,integer,integer,integer,jsonb)','EXECUTE')
     or not has_function_privilege('authenticated','public.transition_delivery_order(uuid,uuid,text,text)','EXECUTE') then
    raise exception 'DM-PR1 delivery RPC grants are missing';
  end if;

  select pg_get_functiondef('public.transition_delivery_order(uuid,uuid,text,text)'::regprocedure) into v_definition;
  if position('invalid_delivery_status_transition' in v_definition)=0
     or position('for update' in lower(v_definition))=0 then
    raise exception 'Delivery status transition must be validated under a row lock';
  end if;

  select pg_get_functiondef('public.create_delivery_order(uuid,uuid,text,text,text,text,jsonb,text,text,text,integer,integer,integer,jsonb)'::regprocedure) into v_definition;
  if position('delivery_address_outside_service_area' in v_definition)=0
     or position('delivery_minimum_order_not_met' in v_definition)=0
     or position('delivery_items_subtotal_mismatch' in v_definition)=0 then
    raise exception 'Delivery serviceability, minimum, and item-total checks are required';
  end if;

  select count(*) into v_count from pg_trigger
   where tgrelid='public.delivery_orders'::regclass
     and tgname='delivery_order_audit_trigger' and not tgisinternal;
  if v_count<>1 then raise exception 'Delivery order audit trigger is missing'; end if;
end $$;
