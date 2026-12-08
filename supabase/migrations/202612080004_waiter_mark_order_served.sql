begin;
create or replace function public.mark_waiter_order_served(p_restaurant_id uuid,p_order_id uuid)
returns void language plpgsql security definer set search_path=''
as $$
declare v_table_id uuid;
begin
 if auth.uid() is null then raise exception 'Authentication required' using errcode='28000'; end if;
 if not public.has_restaurant_role(p_restaurant_id,array['owner','manager','server']) then raise exception 'Waiter or manager access required' using errcode='42501'; end if;
 select table_id into v_table_id from public.restaurant_orders where id=p_order_id and restaurant_id=p_restaurant_id and status='ready' for update;
 if not found then raise exception 'Order is not ready to be served' using errcode='55000'; end if;
 if exists(select 1 from public.restaurant_order_items where restaurant_id=p_restaurant_id and order_id=p_order_id and status not in ('ready','cancelled')) then raise exception 'All active order items must be ready before serving' using errcode='55000'; end if;
 update public.restaurant_order_items set status='served',updated_at=now() where restaurant_id=p_restaurant_id and order_id=p_order_id and status='ready';
 update public.kitchen_tickets set status='served',updated_at=now() where restaurant_id=p_restaurant_id and order_id=p_order_id;
 update public.restaurant_orders set status='served',updated_at=now() where restaurant_id=p_restaurant_id and id=p_order_id and status='ready';
 if v_table_id is not null and not exists(select 1 from public.restaurant_orders where restaurant_id=p_restaurant_id and table_id=v_table_id and id<>p_order_id and status in ('submitted','accepted','preparing','ready')) then
  update public.dining_tables set status='available',updated_at=now() where restaurant_id=p_restaurant_id and id=v_table_id and status='occupied';
 end if;
end; $$;
revoke all on function public.mark_waiter_order_served(uuid,uuid) from public,anon;
grant execute on function public.mark_waiter_order_served(uuid,uuid) to authenticated;
create or replace function public.place_waiter_order(
  p_restaurant_id uuid,
  p_table_id uuid,
  p_guest_count integer,
  p_customer_name text,
  p_notes text,
  p_items jsonb
)
returns uuid
language plpgsql
security definer
set search_path = ''
as $
declare
  v_user uuid := auth.uid();
  v_order uuid;
  v_subtotal bigint := 0;
  v_line record;
  v_item public.menu_items%rowtype;
  v_quantity integer;
  v_total integer;
begin
  if v_user is null then raise exception 'Authentication required' using errcode='28000'; end if;
  if not public.has_restaurant_role(p_restaurant_id,array['owner','manager','server']) then
    raise exception 'Waiter or manager access required' using errcode='42501';
  end if;
  if p_guest_count is null or p_guest_count not between 1 and 100 then
    raise exception 'Guest count must be between 1 and 100' using errcode='22023';
  end if;
  if p_items is null or jsonb_typeof(p_items)<>'array' or jsonb_array_length(p_items) not between 1 and 100 then
    raise exception 'Add at least one menu item' using errcode='22023';
  end if;
  if not exists(select 1 from public.dining_tables t where t.id=p_table_id and t.restaurant_id=p_restaurant_id and t.status in ('available','occupied')) then
    raise exception 'Selected table is not available' using errcode='55000';
  end if;

  for v_line in select value from jsonb_array_elements(p_items) loop
    if jsonb_typeof(v_line.value)<>'object' then raise exception 'Invalid order item' using errcode='22023'; end if;
    if coalesce(v_line.value->>'menu_item_id','') !~* '^[0-9a-f-]{36}
      raise exception 'Invalid menu item' using errcode='22023';
    end if;
    v_quantity := (v_line.value->>'quantity')::integer;
    if v_quantity not between 1 and 100 then raise exception 'Quantity must be between 1 and 100' using errcode='22023'; end if;
    select * into v_item from public.menu_items
      where id=(v_line.value->>'menu_item_id')::uuid and restaurant_id=p_restaurant_id and is_available=true;
    if not found then raise exception 'A selected menu item is unavailable' using errcode='55000'; end if;
    v_subtotal := v_subtotal + (v_item.price_paise::bigint * v_quantity);
    if v_subtotal > 100000000 then raise exception 'Order total is too large' using errcode='22003'; end if;
  end loop;

  v_total := v_subtotal::integer;
  insert into public.restaurant_orders(
    restaurant_id,table_id,source,status,guest_count,customer_name,notes,
    subtotal_paise,discount_paise,tax_paise,total_paise,tax_mode,tax_rate,
    created_by,assigned_to,submitted_at
  ) values (
    p_restaurant_id,p_table_id,'waiter','submitted',p_guest_count,
    nullif(trim(coalesce(p_customer_name,'')),''),coalesce(p_notes,''),
    v_total,0,0,v_total,'none',0,v_user,v_user,now()
  ) returning id into v_order;

  for v_line in select value from jsonb_array_elements(p_items) loop
    v_quantity := (v_line.value->>'quantity')::integer;
    select * into v_item from public.menu_items
      where id=(v_line.value->>'menu_item_id')::uuid and restaurant_id=p_restaurant_id and is_available=true;
    insert into public.restaurant_order_items(
      restaurant_id,order_id,menu_item_id,item_name,quantity,unit_price_paise,options,special_instructions
    ) values (
      p_restaurant_id,v_order,v_item.id,v_item.name,v_quantity,v_item.price_paise,
      '[]'::jsonb,left(coalesce(v_line.value->>'special_instructions',''),500)
    );
  end loop;

  insert into public.kitchen_tickets(restaurant_id,order_id,status,station)
  values(p_restaurant_id,v_order,'new','Main');
  update public.dining_tables set status='occupied',updated_at=now()
   where restaurant_id=p_restaurant_id and id=p_table_id;
  return v_order;
end;
$;
\nrevoke all on function public.place_waiter_order(uuid,uuid,integer,text,text,jsonb) from public,anon;\ngrant execute on function public.place_waiter_order(uuid,uuid,integer,text,text,jsonb) to authenticated;\ncommit; then
      raise exception 'Invalid menu item' using errcode='22023';
    end if;
    v_quantity := (v_line.value->>'quantity')::integer;
    if v_quantity not between 1 and 100 then raise exception 'Quantity must be between 1 and 100' using errcode='22023'; end if;
    select * into v_item from public.menu_items
      where id=(v_line.value->>'menu_item_id')::uuid and restaurant_id=p_restaurant_id and is_available=true;
    if not found then raise exception 'A selected menu item is unavailable' using errcode='55000'; end if;
    v_subtotal := v_subtotal + (v_item.price_paise::bigint * v_quantity);
    if v_subtotal > 100000000 then raise exception 'Order total is too large' using errcode='22003'; end if;
  end loop;

  v_total := v_subtotal::integer;
  insert into public.restaurant_orders(
    restaurant_id,table_id,source,status,guest_count,customer_name,notes,
    subtotal_paise,discount_paise,tax_paise,total_paise,tax_mode,tax_rate,
    created_by,assigned_to,submitted_at
  ) values (
    p_restaurant_id,p_table_id,'waiter','submitted',p_guest_count,
    nullif(trim(coalesce(p_customer_name,'')),''),coalesce(p_notes,''),
    v_total,0,0,v_total,'none',0,v_user,v_user,now()
  ) returning id into v_order;

  for v_line in select value from jsonb_array_elements(p_items) loop
    v_quantity := (v_line.value->>'quantity')::integer;
    select * into v_item from public.menu_items
      where id=(v_line.value->>'menu_item_id')::uuid and restaurant_id=p_restaurant_id and is_available=true;
    insert into public.restaurant_order_items(
      restaurant_id,order_id,menu_item_id,item_name,quantity,unit_price_paise,options,special_instructions
    ) values (
      p_restaurant_id,v_order,v_item.id,v_item.name,v_quantity,v_item.price_paise,
      '[]'::jsonb,left(coalesce(v_line.value->>'special_instructions',''),500)
    );
  end loop;

  insert into public.kitchen_tickets(restaurant_id,order_id,status,station)
  values(p_restaurant_id,v_order,'new','Main');
  update public.dining_tables set status='occupied',updated_at=now()
   where restaurant_id=p_restaurant_id and id=p_table_id;
  return v_order;
end;
$;
\nrevoke all on function public.place_waiter_order(uuid,uuid,integer,text,text,jsonb) from public,anon;\ngrant execute on function public.place_waiter_order(uuid,uuid,integer,text,text,jsonb) to authenticated;\ncommit;