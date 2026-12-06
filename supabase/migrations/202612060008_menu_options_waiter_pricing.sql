-- Server-priced menu variants and add-ons for waiter ordering.
begin;

create index if not exists menu_item_options_active_idx
  on public.menu_item_options(restaurant_id,menu_item_id,option_type,is_active,sort_order);

create or replace function public.place_waiter_order(
  p_restaurant_id uuid,p_table_id uuid,p_guest_count integer,p_customer_name text,p_notes text,p_items jsonb
) returns uuid
language plpgsql security definer set search_path=''
as $$
declare
  v_user uuid:=auth.uid(); v_order uuid; v_subtotal bigint:=0;
  v_line record; v_option record; v_item public.menu_items%rowtype;
  v_quantity integer; v_unit integer; v_delta bigint; v_options jsonb;
begin
  if v_user is null then raise exception 'Authentication required' using errcode='28000'; end if;
  if not public.has_restaurant_role(p_restaurant_id,array['owner','manager','server']) then
    raise exception 'Waiter or manager access required' using errcode='42501';
  end if;
  if p_guest_count is null or p_guest_count not between 1 and 100 then raise exception 'Guest count must be between 1 and 100' using errcode='22023'; end if;
  if p_items is null or jsonb_typeof(p_items)<>'array' or jsonb_array_length(p_items) not between 1 and 100 then raise exception 'Add at least one menu item' using errcode='22023'; end if;
  if not exists(select 1 from public.dining_tables t where t.id=p_table_id and t.restaurant_id=p_restaurant_id and t.status='available' for update) then
    raise exception 'Selected table is not available' using errcode='55000';
  end if;

  for v_line in select value from jsonb_array_elements(p_items) loop
    if jsonb_typeof(v_line.value)<>'object' or coalesce(v_line.value->>'menu_item_id','') !~* '^[0-9a-f-]{36}$' then raise exception 'Invalid order item' using errcode='22023'; end if;
    if coalesce(v_line.value->>'quantity','') !~ '^[0-9]+$' then raise exception 'Invalid quantity' using errcode='22023'; end if;
    v_quantity:=(v_line.value->>'quantity')::integer;
    if v_quantity not between 1 and 100 then raise exception 'Quantity must be between 1 and 100' using errcode='22023'; end if;
    select * into v_item from public.menu_items where id=(v_line.value->>'menu_item_id')::uuid and restaurant_id=p_restaurant_id and is_available=true;
    if not found then raise exception 'A selected menu item is unavailable' using errcode='55000'; end if;
    v_delta:=0;
    if v_line.value ? 'option_ids' then
      if jsonb_typeof(v_line.value->'option_ids')<>'array' or jsonb_array_length(v_line.value->'option_ids')>20 then raise exception 'Invalid item options' using errcode='22023'; end if;
      if exists(select 1 from jsonb_array_elements_text(v_line.value->'option_ids') x where x !~* '^[0-9a-f-]{36}$') then raise exception 'Invalid item option' using errcode='22023'; end if;
      if (select count(*) from jsonb_array_elements_text(v_line.value->'option_ids')) <>
         (select count(distinct x) from jsonb_array_elements_text(v_line.value->'option_ids') x) then raise exception 'Duplicate item option' using errcode='22023'; end if;
      select coalesce(sum(o.price_delta_paise),0) into v_delta
      from public.menu_item_options o
      where o.restaurant_id=p_restaurant_id and o.menu_item_id=v_item.id and o.is_active
        and o.id in (select x::uuid from jsonb_array_elements_text(v_line.value->'option_ids') x);
      if v_delta <> coalesce((select sum(o.price_delta_paise) from public.menu_item_options o
        where o.restaurant_id=p_restaurant_id and o.menu_item_id=v_item.id and o.is_active
          and o.id in (select x::uuid from jsonb_array_elements_text(v_line.value->'option_ids') x)),0)
      then raise exception 'Invalid item options' using errcode='22023'; end if;
      if (select count(*) from jsonb_array_elements_text(v_line.value->'option_ids')) <>
         (select count(*) from public.menu_item_options o where o.restaurant_id=p_restaurant_id and o.menu_item_id=v_item.id and o.is_active and o.id in (select x::uuid from jsonb_array_elements_text(v_line.value->'option_ids') x))
      then raise exception 'An option is no longer available for this item' using errcode='55000'; end if;
    end if;
    v_unit:=v_item.price_paise+v_delta::integer;
    if v_unit<0 or v_unit>100000000 then raise exception 'Invalid customised item price' using errcode='22003'; end if;
    v_subtotal:=v_subtotal+(v_unit::bigint*v_quantity);
    if v_subtotal>100000000 then raise exception 'Order total is too large' using errcode='22003'; end if;
  end loop;

  insert into public.restaurant_orders(restaurant_id,table_id,source,status,guest_count,customer_name,notes,subtotal_paise,discount_paise,tax_paise,total_paise,tax_mode,tax_rate,created_by,assigned_to,submitted_at)
  values(p_restaurant_id,p_table_id,'waiter','submitted',p_guest_count,nullif(trim(coalesce(p_customer_name,'')),''),coalesce(p_notes,''),v_subtotal::integer,0,0,v_subtotal::integer,'none',0,v_user,v_user,now())
  returning id into v_order;

  for v_line in select value from jsonb_array_elements(p_items) loop
    v_quantity:=(v_line.value->>'quantity')::integer;
    select * into v_item from public.menu_items where id=(v_line.value->>'menu_item_id')::uuid and restaurant_id=p_restaurant_id and is_available=true;
    v_delta:=0;
    select coalesce(sum(o.price_delta_paise),0) into v_delta from public.menu_item_options o
      where o.restaurant_id=p_restaurant_id and o.menu_item_id=v_item.id and o.is_active
      and o.id in (select x::uuid from jsonb_array_elements_text(coalesce(v_line.value->'option_ids','[]'::jsonb)) x);
    v_unit:=v_item.price_paise+v_delta::integer;
    select coalesce(jsonb_agg(jsonb_build_object('id',o.id,'name',o.name,'option_type',o.option_type,'price_delta_paise',o.price_delta_paise) order by o.sort_order,o.name),'[]'::jsonb)
      into v_options from public.menu_item_options o
      where o.restaurant_id=p_restaurant_id and o.menu_item_id=v_item.id and o.is_active
      and o.id in (select x::uuid from jsonb_array_elements_text(coalesce(v_line.value->'option_ids','[]'::jsonb)) x);
    insert into public.restaurant_order_items(restaurant_id,order_id,menu_item_id,item_name,quantity,unit_price_paise,options,special_instructions)
    values(p_restaurant_id,v_order,v_item.id,v_item.name,v_quantity,v_unit,v_options,left(coalesce(v_line.value->>'special_instructions',''),500));
  end loop;
  insert into public.kitchen_tickets(restaurant_id,order_id,status,station) values(p_restaurant_id,v_order,'new','Main');
  update public.dining_tables set status='occupied',updated_at=now() where restaurant_id=p_restaurant_id and id=p_table_id;
  return v_order;
end; $$;
revoke all on function public.place_waiter_order(uuid,uuid,integer,text,text,jsonb) from public,anon;
grant execute on function public.place_waiter_order(uuid,uuid,integer,text,text,jsonb) to authenticated;
commit;
