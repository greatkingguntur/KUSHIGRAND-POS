-- Hotel food ordering: use hotel reservation identity, shared restaurant menu and shared Kitchen KOT.
begin;

create table if not exists public.hotel_guest_folio_food_charges (
  id uuid primary key default gen_random_uuid(),
  hotel_id uuid not null references public.hotel_properties(id) on delete restrict,
  restaurant_id uuid not null references public.restaurants(id) on delete restrict,
  reservation_id uuid not null references public.hotel_reservations(id) on delete restrict,
  room_id uuid not null references public.hotel_rooms(id) on delete restrict,
  order_id uuid not null references public.restaurant_orders(id) on delete restrict,
  description text not null,
  amount_paise bigint not null check(amount_paise>=0),
  created_by uuid references auth.users(id) on delete set null,
  created_at timestamptz not null default now(),
  unique(order_id)
);
create index if not exists hotel_guest_folio_food_charges_history_idx
 on public.hotel_guest_folio_food_charges(hotel_id,reservation_id,created_at desc);
alter table public.hotel_guest_folio_food_charges enable row level security;
revoke all on public.hotel_guest_folio_food_charges from anon,authenticated;
grant all on public.hotel_guest_folio_food_charges to service_role;

create or replace function public.place_hotel_food_order(
 p_hotel_id uuid,p_reservation_id uuid,p_items jsonb,p_notes text default null
) returns uuid
language plpgsql security definer set search_path=public,pg_temp
as $$
declare
 v_user uuid:=auth.uid();
 v_restaurant uuid;
 v_booking public.hotel_reservations%rowtype;
 v_room public.hotel_rooms%rowtype;
 v_guest public.hotel_guests%rowtype;
 v_item public.menu_items%rowtype;
 v_order uuid;
 v_line jsonb;
 v_qty integer;
 v_delta bigint;
 v_unit bigint;
 v_subtotal bigint:=0;
 v_options jsonb;
begin
 if v_user is null then raise exception 'authentication_required' using errcode='28000'; end if;
 select restaurant_id into v_restaurant from public.hotel_properties where id=p_hotel_id;
 if v_restaurant is null then raise exception 'hotel_not_found' using errcode='P0002'; end if;
 if not exists(select 1 from public.restaurant_memberships
   where restaurant_id=v_restaurant and user_id=v_user and status='active'
   and role in ('owner','manager')) then
   raise exception 'hotel_food_order_access_required' using errcode='42501';
 end if;
 if p_items is null or jsonb_typeof(p_items)<>'array' or jsonb_array_length(p_items) not between 1 and 100 then
   raise exception 'add_at_least_one_menu_item' using errcode='22023';
 end if;
 select * into v_booking from public.hotel_reservations
  where hotel_id=p_hotel_id and id=p_reservation_id and status='checked_in' for update;
 if not found or v_booking.room_id is null then raise exception 'active_checked_in_room_stay_required' using errcode='55000'; end if;
 select * into v_room from public.hotel_rooms where hotel_id=p_hotel_id and id=v_booking.room_id;
 if not found then raise exception 'hotel_room_not_found' using errcode='P0002'; end if;
 select * into v_guest from public.hotel_guests where hotel_id=p_hotel_id and id=v_booking.guest_id;
 if not found then raise exception 'hotel_guest_not_found' using errcode='P0002'; end if;
 for v_line in select value from jsonb_array_elements(p_items) loop
  if coalesce(v_line->>'menu_item_id','') !~* '^[0-9a-f-]{36}$'
    or coalesce(v_line->>'quantity','') !~ '^[0-9]+$' then
    raise exception 'invalid_order_item' using errcode='22023';
  end if;
  v_qty:=(v_line->>'quantity')::integer;
  if v_qty not between 1 and 100 then raise exception 'invalid_item_quantity' using errcode='22023'; end if;
  select * into v_item from public.menu_items
   where restaurant_id=v_restaurant and id=(v_line->>'menu_item_id')::uuid and is_available;
  if not found then raise exception 'menu_item_unavailable' using errcode='55000'; end if;
  if jsonb_typeof(coalesce(v_line->'option_ids','[]'::jsonb))<>'array'
    or jsonb_array_length(coalesce(v_line->'option_ids','[]'::jsonb))>20 then
    raise exception 'invalid_menu_options' using errcode='22023';
  end if;
  if exists(select 1 from jsonb_array_elements_text(coalesce(v_line->'option_ids','[]'::jsonb)) x where x !~* '^[0-9a-f-]{36}$') then
    raise exception 'invalid_menu_option' using errcode='22023';
  end if;
  select coalesce(sum(o.price_delta_paise),0) into v_delta
   from public.menu_item_options o where o.restaurant_id=v_restaurant and o.menu_item_id=v_item.id and o.is_active
    and o.id in(select x::uuid from jsonb_array_elements_text(coalesce(v_line->'option_ids','[]'::jsonb)) x);
  if jsonb_array_length(coalesce(v_line->'option_ids','[]'::jsonb)) <>
    (select count(*) from public.menu_item_options o where o.restaurant_id=v_restaurant and o.menu_item_id=v_item.id and o.is_active
     and o.id in(select x::uuid from jsonb_array_elements_text(coalesce(v_line->'option_ids','[]'::jsonb)) x)) then
    raise exception 'menu_option_unavailable' using errcode='55000';
  end if;
  v_unit:=v_item.price_paise+v_delta;
  if v_unit<0 then raise exception 'invalid_customised_item_price' using errcode='22023'; end if;
  v_subtotal:=v_subtotal+(v_unit*v_qty);
  if v_subtotal>100000000 then raise exception 'order_total_too_large' using errcode='22003'; end if;
 end loop;

 insert into public.restaurant_orders(
  restaurant_id,table_id,source,status,guest_count,customer_name,notes,
  subtotal_paise,discount_paise,tax_paise,total_paise,tax_mode,tax_rate,
  created_by,assigned_to,submitted_at
 ) values(
  v_restaurant,null,'room_service','submitted',1,
  'Hotel · Room '||v_room.room_number||' · '||v_guest.full_name,
  left('HOTEL ROOM SERVICE · Room '||v_room.room_number||case when nullif(trim(coalesce(p_notes,'')),'') is null then '' else ' · '||trim(p_notes) end,1000),
  v_subtotal::integer,0,0,v_subtotal::integer,'none',0,v_user,v_user,now()
 ) returning id into v_order;

 for v_line in select value from jsonb_array_elements(p_items) loop
  v_qty:=(v_line->>'quantity')::integer;
  select * into v_item from public.menu_items where restaurant_id=v_restaurant and id=(v_line->>'menu_item_id')::uuid and is_available;
  select coalesce(sum(o.price_delta_paise),0) into v_delta from public.menu_item_options o
   where o.restaurant_id=v_restaurant and o.menu_item_id=v_item.id and o.is_active
    and o.id in(select x::uuid from jsonb_array_elements_text(coalesce(v_line->'option_ids','[]'::jsonb)) x);
  v_unit:=v_item.price_paise+v_delta;
  select coalesce(jsonb_agg(jsonb_build_object('id',o.id,'name',o.name,'option_type',o.option_type,'price_delta_paise',o.price_delta_paise) order by o.sort_order,o.name),'[]'::jsonb)
   into v_options from public.menu_item_options o where o.restaurant_id=v_restaurant and o.menu_item_id=v_item.id and o.is_active
    and o.id in(select x::uuid from jsonb_array_elements_text(coalesce(v_line->'option_ids','[]'::jsonb)) x);
  insert into public.restaurant_order_items(restaurant_id,order_id,menu_item_id,item_name,quantity,unit_price_paise,options,special_instructions)
   values(v_restaurant,v_order,v_item.id,v_item.name,v_qty,v_unit::integer,v_options,left(coalesce(v_line->>'special_instructions',''),500));
 end loop;
 insert into public.kitchen_tickets(restaurant_id,order_id,status,station)
 values(v_restaurant,v_order,'new','Hotel Room Service');
 insert into public.hotel_guest_folio_food_charges(hotel_id,restaurant_id,reservation_id,room_id,order_id,description,amount_paise,created_by)
 values(p_hotel_id,v_restaurant,p_reservation_id,v_room.id,v_order,'Food order · Room '||v_room.room_number,v_subtotal,v_user);
 return v_order;
end;
$$;
-- Compatibility overload for deployed clients using the alternate named-argument shape.
create or replace function public.place_hotel_food_order(
 p_hotel_id uuid,p_items jsonb,p_notes text,p_reservation_id uuid
) returns uuid
language sql security definer set search_path=public,pg_temp
as $
 select public.place_hotel_food_order(p_hotel_id,p_reservation_id,p_items,p_notes);
$;
revoke all on function public.place_hotel_food_order(uuid,jsonb,text,uuid) from public,anon;
grant execute on function public.place_hotel_food_order(uuid,jsonb,text,uuid) to authenticated;

revoke all on function public.place_hotel_food_order(uuid,uuid,jsonb,text) from public,anon;
grant execute on function public.place_hotel_food_order(uuid,uuid,jsonb,text) to authenticated;
commit;
notify pgrst,'reload schema';
