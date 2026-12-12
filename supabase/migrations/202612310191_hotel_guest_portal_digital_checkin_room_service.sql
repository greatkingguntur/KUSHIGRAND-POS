-- Hotel Guest Portal PR2: digital pre-arrival registration, staff approval and public room service.
begin;

-- Public guest orders are authenticated by the booking's private access code rather than a POS user.
-- Keep the creator nullable for these orders; authenticated staff-created orders are unchanged.
alter table public.restaurant_orders alter column created_by drop not null;

create table if not exists public.hotel_guest_checkin_submissions (
  id uuid primary key default gen_random_uuid(),
  hotel_id uuid not null references public.hotel_properties(id) on delete cascade,
  reservation_id uuid not null,
  guest_id uuid not null,
  full_legal_name text not null check(char_length(trim(full_legal_name)) between 2 and 160),
  email text not null check(char_length(email) between 5 and 254),
  phone text not null check(char_length(phone) between 7 and 25),
  address text not null check(char_length(trim(address)) between 5 and 1000),
  nationality text,
  document_type text not null check(document_type in ('passport','national_id','driving_license','voter_id','visa','other')),
  document_last_four text check(document_last_four is null or document_last_four ~ '^[A-Za-z0-9]{4}$'),
  document_storage_path text not null,
  additional_guests jsonb not null default '[]'::jsonb check(jsonb_typeof(additional_guests)='array'),
  guest_notes text,
  status text not null default 'pending' check(status in ('pending','approved','rejected')),
  staff_notes text,
  reviewed_by uuid references auth.users(id) on delete set null,
  reviewed_at timestamptz,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique(hotel_id,reservation_id),
  foreign key(hotel_id,reservation_id) references public.hotel_reservations(hotel_id,id) on delete cascade,
  foreign key(hotel_id,guest_id) references public.hotel_guests(hotel_id,id) on delete restrict,
  check(status<>'approved' or (reviewed_by is not null and reviewed_at is not null))
);
create index if not exists hotel_guest_checkin_review_idx
  on public.hotel_guest_checkin_submissions(hotel_id,status,created_at desc);
alter table public.hotel_guest_checkin_submissions enable row level security;
revoke all on public.hotel_guest_checkin_submissions from anon,authenticated;
grant all on public.hotel_guest_checkin_submissions to service_role;
create policy hotel_guest_checkin_staff_read on public.hotel_guest_checkin_submissions
  for select to authenticated using(public.is_hotel_member(hotel_id));

create table if not exists public.hotel_guest_portal_room_service_requests (
  id uuid primary key default gen_random_uuid(),
  hotel_id uuid not null references public.hotel_properties(id) on delete cascade,
  reservation_id uuid not null,
  request_id uuid not null,
  order_id uuid not null references public.restaurant_orders(id) on delete restrict,
  created_at timestamptz not null default now(),
  unique(hotel_id,request_id),
  unique(order_id),
  foreign key(hotel_id,reservation_id) references public.hotel_reservations(hotel_id,id) on delete restrict
);
alter table public.hotel_guest_portal_room_service_requests enable row level security;
revoke all on public.hotel_guest_portal_room_service_requests from anon,authenticated;
grant all on public.hotel_guest_portal_room_service_requests to service_role;

create or replace function public.hotel_guest_portal_menu(p_slug text)
returns jsonb language plpgsql security definer set search_path=''
as $menu$
declare v_restaurant uuid; v_result jsonb;
begin
 select restaurant_id into v_restaurant from public.hotel_properties
  where lower(public_booking_slug)=lower(trim(p_slug)) and is_active and public_booking_enabled limit 1;
 if v_restaurant is null then raise exception 'property_not_found' using errcode='P0002'; end if;
 select coalesce(jsonb_agg(
   jsonb_build_object(
    'id',mi.id,'name',mi.name,'price_paise',mi.price_paise,
    'description',to_jsonb(mi)->>'description',
    'image_url',coalesce(to_jsonb(mi)->>'image_url',to_jsonb(mi)->>'photo_url',to_jsonb(mi)->>'image_path'),
    'category_id',mi.category_id,
    'options',coalesce((
     select jsonb_agg(jsonb_build_object('id',mo.id,'name',mo.name,
       'option_type',mo.option_type,'price_delta_paise',mo.price_delta_paise)
       order by mo.sort_order,mo.name)
     from public.menu_item_options mo where mo.restaurant_id=v_restaurant
       and mo.menu_item_id=mi.id and mo.is_active
    ),'[]'::jsonb)
   )
   order by mi.sort_order,mi.name
 ),'[]'::jsonb) into v_result
 from public.menu_items mi
 where mi.restaurant_id=v_restaurant and mi.is_available;
 return v_result;
end;
$menu$;

create or replace function public.hotel_guest_portal_room_service(
 p_slug text,p_booking_reference text,p_access_code text,p_items jsonb,
 p_notes text default null,p_request_id uuid default null
) returns jsonb language plpgsql security definer set search_path=''
as $room_service$
declare
 v_hotel public.hotel_properties%rowtype;
 v_res public.hotel_reservations%rowtype;
 v_room public.hotel_rooms%rowtype;
 v_guest public.hotel_guests%rowtype;
 v_item public.menu_items%rowtype;
 v_restaurant uuid;
 v_order uuid;
 v_line jsonb;
 v_qty integer;
 v_delta bigint;
 v_unit bigint;
 v_subtotal bigint:=0;
 v_options jsonb;
 v_existing uuid;
begin
 if p_slug is null or p_booking_reference is null or p_access_code is null
   or length(trim(p_access_code))<8 or p_items is null
   or jsonb_typeof(p_items)<>'array' or jsonb_array_length(p_items) not between 1 and 50
   or p_request_id is null then
   raise exception 'invalid_room_service_request' using errcode='22023';
 end if;
 select * into v_hotel from public.hotel_properties h
  where lower(h.public_booking_slug)=lower(trim(p_slug)) and h.is_active and h.public_booking_enabled limit 1;
 if not found then raise exception 'booking_not_found' using errcode='P0002'; end if;
 select * into v_res from public.hotel_reservations r
  where r.hotel_id=v_hotel.id and upper(r.reservation_number)=upper(trim(p_booking_reference))
   and r.guest_portal_access_hash=encode(extensions.digest(upper(trim(p_access_code)),'sha256'),'hex')
  for update;
 if not found or v_res.status<>'checked_in' or v_res.room_id is null then
   raise exception 'active_checked_in_stay_required' using errcode='42501';
 end if;
 select order_id into v_existing from public.hotel_guest_portal_room_service_requests
  where hotel_id=v_hotel.id and request_id=p_request_id;
 if v_existing is not null then return jsonb_build_object('order_id',v_existing,'duplicate',true); end if;
 select * into v_room from public.hotel_rooms where hotel_id=v_hotel.id and id=v_res.room_id;
 select * into v_guest from public.hotel_guests where hotel_id=v_hotel.id and id=v_res.guest_id;
 v_restaurant:=v_hotel.restaurant_id;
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
  select coalesce(sum(o.price_delta_paise),0) into v_delta
   from public.menu_item_options o where o.restaurant_id=v_restaurant
    and o.menu_item_id=v_item.id and o.is_active
    and o.id in(select x::uuid from jsonb_array_elements_text(coalesce(v_line->'option_ids','[]'::jsonb)) x);
  if jsonb_array_length(coalesce(v_line->'option_ids','[]'::jsonb)) <>
   (select count(*) from public.menu_item_options o where o.restaurant_id=v_restaurant
    and o.menu_item_id=v_item.id and o.is_active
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
  left('GUEST PORTAL ROOM SERVICE · Reservation '||v_res.reservation_number||
    ' · Room '||v_room.room_number||case when nullif(trim(coalesce(p_notes,'')),'') is null then '' else ' · '||trim(p_notes) end,1000),
  v_subtotal::integer,0,0,v_subtotal::integer,'none',0,null,null,now()
 ) returning id into v_order;
 for v_line in select value from jsonb_array_elements(p_items) loop
  v_qty:=(v_line->>'quantity')::integer;
  select * into v_item from public.menu_items where restaurant_id=v_restaurant
   and id=(v_line->>'menu_item_id')::uuid and is_available;
  select coalesce(sum(o.price_delta_paise),0) into v_delta from public.menu_item_options o
   where o.restaurant_id=v_restaurant and o.menu_item_id=v_item.id and o.is_active
    and o.id in(select x::uuid from jsonb_array_elements_text(coalesce(v_line->'option_ids','[]'::jsonb)) x);
  v_unit:=v_item.price_paise+v_delta;
  select coalesce(jsonb_agg(jsonb_build_object('id',o.id,'name',o.name,'option_type',o.option_type,'price_delta_paise',o.price_delta_paise) order by o.sort_order,o.name),'[]'::jsonb)
   into v_options from public.menu_item_options o where o.restaurant_id=v_restaurant
    and o.menu_item_id=v_item.id and o.is_active
    and o.id in(select x::uuid from jsonb_array_elements_text(coalesce(v_line->'option_ids','[]'::jsonb)) x);
  insert into public.restaurant_order_items(restaurant_id,order_id,menu_item_id,item_name,quantity,unit_price_paise,options,special_instructions)
   values(v_restaurant,v_order,v_item.id,v_item.name,v_qty,v_unit::integer,v_options,left(coalesce(v_line->>'special_instructions',''),500));
 end loop;
 insert into public.kitchen_tickets(restaurant_id,order_id,status,station)
 values(v_restaurant,v_order,'new','Hotel Room Service');
 insert into public.hotel_guest_folio_food_charges(hotel_id,restaurant_id,reservation_id,room_id,order_id,description,amount_paise,created_by)
 values(v_hotel.id,v_restaurant,v_res.id,v_room.id,v_order,'Guest portal food order · Room '||v_room.room_number,v_subtotal,null);
 insert into public.hotel_guest_portal_room_service_requests(hotel_id,reservation_id,request_id,order_id)
 values(v_hotel.id,v_res.id,p_request_id,v_order);
 return jsonb_build_object('order_id',v_order,'status','submitted','room_number',v_room.room_number,'total_paise',v_subtotal);
end;
$room_service$;

revoke all on function public.hotel_guest_portal_menu(text) from public,authenticated;
revoke all on function public.hotel_guest_portal_room_service(text,text,text,jsonb,text,uuid) from public,authenticated;
grant execute on function public.hotel_guest_portal_menu(text) to anon;
grant execute on function public.hotel_guest_portal_room_service(text,text,text,jsonb,text,uuid) to anon;

commit;
notify pgrst,'reload schema';
