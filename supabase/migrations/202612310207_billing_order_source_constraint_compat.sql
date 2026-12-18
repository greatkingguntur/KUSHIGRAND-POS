-- Billing POS order source must use the existing restaurant_orders source contract.
-- Delivery/takeaway/counter are represented by order_type, not source.
begin;
create or replace function public.create_billing_order(
 p_restaurant_id uuid,p_order_type text,p_table_id uuid,p_customer_id uuid,
 p_customer_name text,p_customer_phone text,p_notes text,p_items jsonb,p_idempotency_key text
) returns uuid language plpgsql security definer set search_path='' as $$
declare v_user uuid:=auth.uid();v_order uuid;v_item jsonb;v_menu public.menu_items%rowtype;v_qty integer;v_sub bigint:=0;v_source text;
begin
 if v_user is null then raise exception 'Authentication required' using errcode='28000'; end if;
 if not public.has_restaurant_role(p_restaurant_id,array['owner','manager','cashier']) then raise exception 'Billing access required' using errcode='42501'; end if;
 if p_order_type not in ('dine_in','delivery','takeaway','counter') then raise exception 'Invalid order type' using errcode='22023'; end if;
 if p_idempotency_key is null or char_length(p_idempotency_key) not between 8 and 160 then raise exception 'A valid order reference is required' using errcode='22023'; end if;
 select order_id into v_order from public.billing_order_idempotency where restaurant_id=p_restaurant_id and idempotency_key=p_idempotency_key;
 if v_order is not null then return v_order; end if;
 if p_order_type='dine_in' then
  if p_table_id is null or not exists(select 1 from public.dining_tables where id=p_table_id and restaurant_id=p_restaurant_id and status='available') then raise exception 'Select an available table for dine-in' using errcode='55000'; end if;
 elsif p_table_id is not null then raise exception 'Only dine-in orders can use a table' using errcode='22023'; end if;
 if p_customer_id is not null and not exists(select 1 from public.billing_customers where id=p_customer_id and restaurant_id=p_restaurant_id and is_active) then raise exception 'Customer not found' using errcode='P0002'; end if;
 if jsonb_typeof(p_items)<>'array' or jsonb_array_length(p_items) not between 1 and 100 then raise exception 'Add one or more valid items' using errcode='22023'; end if;
 for v_item in select value from jsonb_array_elements(p_items) loop
  if coalesce(v_item->>'menu_item_id','') !~* '^[0-9a-f-]{36}$'
   or coalesce(v_item->>'quantity','') !~ '^[1-9][0-9]{0,2}$' then raise exception 'Invalid order item or quantity' using errcode='22023'; end if;
  v_qty:=(v_item->>'quantity')::integer;
  select * into v_menu from public.menu_items where id=(v_item->>'menu_item_id')::uuid and restaurant_id=p_restaurant_id and is_available=true;
  if not found then raise exception 'A selected menu item is unavailable' using errcode='55000'; end if;
  v_sub:=v_sub+v_menu.price_paise::bigint*v_qty;
  if v_sub>100000000 then raise exception 'Order total exceeds the allowed limit' using errcode='22003'; end if;
 end loop;
 v_source:='billing';
 insert into public.restaurant_orders(restaurant_id,created_by,cashier_user_id,table_id,order_type,source,status,guest_count,customer_id,customer_name,customer_phone,notes,subtotal_paise,discount_paise,tax_paise,total_paise,tax_mode,tax_rate,billing_reference,submitted_at)
 values(p_restaurant_id,v_user,v_user,p_table_id,p_order_type,v_source,'submitted',1,p_customer_id,left(coalesce(p_customer_name,''),120),left(coalesce(p_customer_phone,''),20),left(coalesce(p_notes,''),1000),v_sub::integer,0,0,v_sub::integer,'none',0,p_idempotency_key,now())
 returning id into v_order;
 for v_item in select value from jsonb_array_elements(p_items) loop
  v_qty:=(v_item->>'quantity')::integer;
  select * into v_menu from public.menu_items where id=(v_item->>'menu_item_id')::uuid and restaurant_id=p_restaurant_id and is_available=true;
  insert into public.restaurant_order_items(restaurant_id,order_id,menu_item_id,item_name,quantity,unit_price_paise,options,special_instructions)
  values(p_restaurant_id,v_order,v_menu.id,v_menu.name,v_qty,v_menu.price_paise,'[]'::jsonb,left(coalesce(v_item->>'special_instructions',''),500));
 end loop;
 insert into public.kitchen_tickets(restaurant_id,order_id,status,station) values(p_restaurant_id,v_order,'new','Main');
 if p_table_id is not null then update public.dining_tables set status='occupied',updated_at=now() where id=p_table_id and restaurant_id=p_restaurant_id; end if;
 insert into public.billing_order_idempotency(restaurant_id,idempotency_key,order_id,operation) values(p_restaurant_id,p_idempotency_key,v_order,'create');
 return v_order;
exception when unique_violation then
 select order_id into v_order from public.billing_order_idempotency where restaurant_id=p_restaurant_id and idempotency_key=p_idempotency_key;
 if v_order is not null then return v_order; end if;
 raise;
end $$;
revoke all on function public.create_billing_order(uuid,text,uuid,uuid,text,text,text,jsonb,text) from public,anon;
grant execute on function public.create_billing_order(uuid,text,uuid,uuid,text,text,text,jsonb,text) to authenticated;


commit;
notify pgrst,'reload schema';
