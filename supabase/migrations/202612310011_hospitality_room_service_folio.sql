-- Hospitality Room Service + guest folio foundations (RS-01..RS-13, RF-01..RF-07).
begin;

alter table public.restaurant_orders
  add column if not exists hospitality_room_id uuid,
  add column if not exists hospitality_stay_id uuid;
alter table public.restaurant_orders drop constraint if exists restaurant_orders_source_check;
alter table public.restaurant_orders add constraint restaurant_orders_source_check
  check (source in ('waiter','billing','online','room_service','function_hall'));
-- This migration is also present in the earlier room-service rollout.
-- Guard both constraints so applying the later compatibility copy is safe.
do $constraint_guard$
begin
  if not exists (
    select 1 from pg_constraint
    where conname = 'restaurant_orders_hospitality_room_fk'
      and conrelid = 'public.restaurant_orders'::regclass
  ) then
    alter table public.restaurant_orders
      add constraint restaurant_orders_hospitality_room_fk
      foreign key (restaurant_id,hospitality_room_id)
      references public.hospitality_rooms(restaurant_id,id) on delete restrict;
  end if;

  if not exists (
    select 1 from pg_constraint
    where conname = 'restaurant_orders_hospitality_stay_fk'
      and conrelid = 'public.restaurant_orders'::regclass
  ) then
    alter table public.restaurant_orders
      add constraint restaurant_orders_hospitality_stay_fk
      foreign key (restaurant_id,hospitality_stay_id)
      references public.hospitality_guest_stays(restaurant_id,id) on delete restrict;
  end if;
end
$constraint_guard$;

create table if not exists public.hospitality_guest_folios (
  id uuid primary key default gen_random_uuid(),
  restaurant_id uuid not null references public.restaurants(id) on delete restrict,
  stay_id uuid not null,
  status text not null default 'open' check(status in ('open','closed')),
  subtotal_paise bigint not null default 0 check(subtotal_paise>=0),
  discount_paise bigint not null default 0 check(discount_paise>=0),
  tax_paise bigint not null default 0 check(tax_paise>=0),
  total_paise bigint not null default 0 check(total_paise>=0),
  paid_paise bigint not null default 0 check(paid_paise>=0),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique(restaurant_id,id),
  unique(restaurant_id,stay_id),
  foreign key(restaurant_id,stay_id)
    references public.hospitality_guest_stays(restaurant_id,id) on delete restrict,
  check(discount_paise<=subtotal_paise),
  check(total_paise=subtotal_paise-discount_paise+tax_paise),
  check(paid_paise<=total_paise)
);
create table if not exists public.hospitality_folio_charges (
  id uuid primary key default gen_random_uuid(),
  restaurant_id uuid not null references public.restaurants(id) on delete restrict,
  folio_id uuid not null,
  stay_id uuid not null,
  order_id uuid,
  charge_type text not null check(charge_type in ('room_service','room_tariff','food_beverage','laundry','other')),
  description text not null check(char_length(trim(description)) between 1 and 240),
  quantity numeric(10,3) not null default 1 check(quantity>0),
  unit_amount_paise bigint not null check(unit_amount_paise>=0),
  amount_paise bigint not null check(amount_paise>=0),
  created_by uuid references auth.users(id) on delete set null,
  created_at timestamptz not null default now(),
  unique(restaurant_id,id),
  foreign key(restaurant_id,folio_id) references public.hospitality_guest_folios(restaurant_id,id) on delete restrict,
  foreign key(restaurant_id,stay_id) references public.hospitality_guest_stays(restaurant_id,id) on delete restrict,
  foreign key(restaurant_id,order_id) references public.restaurant_orders(restaurant_id,id) on delete restrict
);
create index if not exists hospitality_folio_charges_history_idx
 on public.hospitality_folio_charges(restaurant_id,folio_id,created_at);
create index if not exists restaurant_orders_room_service_idx
 on public.restaurant_orders(restaurant_id,hospitality_stay_id,created_at desc)
 where source='room_service';

alter table public.hospitality_guest_folios enable row level security;
alter table public.hospitality_folio_charges enable row level security;
revoke all on public.hospitality_guest_folios,public.hospitality_folio_charges from anon,authenticated;
grant all on public.hospitality_guest_folios,public.hospitality_folio_charges to service_role;

create or replace function public.place_hospitality_room_service_order(
 p_restaurant_id uuid,p_stay_id uuid,p_items jsonb,p_notes text default null
) returns uuid
language plpgsql security definer set search_path=''
as $$
declare
 v_user uuid:=auth.uid();
 v_stay public.hospitality_guest_stays%rowtype;
 v_room public.hospitality_rooms%rowtype;
 v_order uuid;
 v_folio uuid;
 v_line jsonb;
 v_item public.menu_items%rowtype;
 v_qty integer;
 v_delta bigint;
 v_unit integer;
 v_subtotal bigint:=0;
 v_options jsonb;
begin
 if v_user is null then raise exception 'Authentication required' using errcode='28000'; end if;
 if not public.has_restaurant_role(p_restaurant_id,array['owner','manager','server']) then
  raise exception 'Room service access required' using errcode='42501';
 end if;
 if p_items is null or jsonb_typeof(p_items)<>'array' or jsonb_array_length(p_items) not between 1 and 100 then
  raise exception 'Add at least one menu item' using errcode='22023';
 end if;
 select * into v_stay from public.hospitality_guest_stays
  where restaurant_id=p_restaurant_id and id=p_stay_id and status='active' for update;
 if not found then raise exception 'No active guest stay for this room' using errcode='55000'; end if;
 select * into v_room from public.hospitality_rooms
  where restaurant_id=p_restaurant_id and id=v_stay.room_id and is_active;
 if not found then raise exception 'Stay room is unavailable' using errcode='55000'; end if;
 for v_line in select value from jsonb_array_elements(p_items) loop
  if coalesce(v_line->>'menu_item_id','') !~* '^[0-9a-f-]{36}$'
     or coalesce(v_line->>'quantity','') !~ '^[0-9]+$' then
   raise exception 'Invalid room service item' using errcode='22023';
  end if;
  v_qty:=(v_line->>'quantity')::integer;
  if v_qty not between 1 and 100 then raise exception 'Invalid item quantity' using errcode='22023'; end if;
  select * into v_item from public.menu_items
   where restaurant_id=p_restaurant_id and id=(v_line->>'menu_item_id')::uuid and is_available;
  if not found then raise exception 'Menu item unavailable' using errcode='55000'; end if;
  if jsonb_typeof(coalesce(v_line->'option_ids','[]'::jsonb))<>'array'
     or jsonb_array_length(coalesce(v_line->'option_ids','[]'::jsonb))>20 then
   raise exception 'Invalid menu options' using errcode='22023';
  end if;
  if exists(select 1 from jsonb_array_elements_text(coalesce(v_line->'option_ids','[]'::jsonb)) x
    where x !~* '^[0-9a-f-]{36}$') then raise exception 'Invalid menu option' using errcode='22023'; end if;
  select coalesce(sum(o.price_delta_paise),0) into v_delta
   from public.menu_item_options o
   where o.restaurant_id=p_restaurant_id and o.menu_item_id=v_item.id and o.is_active
    and o.id in(select x::uuid from jsonb_array_elements_text(coalesce(v_line->'option_ids','[]'::jsonb)) x);
  if jsonb_array_length(coalesce(v_line->'option_ids','[]'::jsonb)) <>
    (select count(*) from public.menu_item_options o where o.restaurant_id=p_restaurant_id
      and o.menu_item_id=v_item.id and o.is_active
      and o.id in(select x::uuid from jsonb_array_elements_text(coalesce(v_line->'option_ids','[]'::jsonb)) x)) then
   raise exception 'Menu option is no longer available' using errcode='55000';
  end if;
  v_unit:=v_item.price_paise+v_delta::integer;
  if v_unit<0 then raise exception 'Invalid customised item price' using errcode='22023'; end if;
  v_subtotal:=v_subtotal+(v_unit::bigint*v_qty);
  if v_subtotal>100000000 then raise exception 'Order total is too large' using errcode='22003'; end if;
 end loop;

 insert into public.hospitality_guest_folios(restaurant_id,stay_id)
 values(p_restaurant_id,p_stay_id)
 on conflict(restaurant_id,stay_id) do update set updated_at=now()
 returning id into v_folio;
 if (select status from public.hospitality_guest_folios where id=v_folio and restaurant_id=p_restaurant_id)<>'open' then
  raise exception 'Guest folio is closed' using errcode='55000';
 end if;

 insert into public.restaurant_orders(
  restaurant_id,table_id,source,status,guest_count,customer_name,notes,
  subtotal_paise,discount_paise,tax_paise,total_paise,tax_mode,tax_rate,
  created_by,assigned_to,submitted_at,hospitality_room_id,hospitality_stay_id
 ) values(
  p_restaurant_id,null,'room_service','submitted',1,null,'',
  v_subtotal::integer,0,0,v_subtotal::integer,'none',0,
  v_user,v_user,now(),v_stay.room_id,v_stay.id
 ) returning id into v_order;

 for v_line in select value from jsonb_array_elements(p_items) loop
  v_qty:=(v_line->>'quantity')::integer;
  select * into v_item from public.menu_items
   where restaurant_id=p_restaurant_id and id=(v_line->>'menu_item_id')::uuid and is_available;
  select coalesce(sum(o.price_delta_paise),0) into v_delta
   from public.menu_item_options o where o.restaurant_id=p_restaurant_id
    and o.menu_item_id=v_item.id and o.is_active
    and o.id in(select x::uuid from jsonb_array_elements_text(coalesce(v_line->'option_ids','[]'::jsonb)) x);
  v_unit:=v_item.price_paise+v_delta::integer;
  select coalesce(jsonb_agg(jsonb_build_object('id',o.id,'name',o.name,'option_type',o.option_type,'price_delta_paise',o.price_delta_paise) order by o.sort_order,o.name),'[]'::jsonb)
   into v_options from public.menu_item_options o
   where o.restaurant_id=p_restaurant_id and o.menu_item_id=v_item.id and o.is_active
    and o.id in(select x::uuid from jsonb_array_elements_text(coalesce(v_line->'option_ids','[]'::jsonb)) x);
  insert into public.restaurant_order_items(restaurant_id,order_id,menu_item_id,item_name,quantity,unit_price_paise,options,special_instructions)
   values(p_restaurant_id,v_order,v_item.id,v_item.name,v_qty,v_unit,v_options,left(coalesce(v_line->>'special_instructions',''),500));
 end loop;
 insert into public.kitchen_tickets(restaurant_id,order_id,status,station)
 values(p_restaurant_id,v_order,'new','Room Service');
 insert into public.hospitality_folio_charges(
  restaurant_id,folio_id,stay_id,order_id,charge_type,description,quantity,unit_amount_paise,amount_paise,created_by
 ) values(p_restaurant_id,v_folio,v_stay.id,v_order,'room_service',
  'Room service order #'||v_order::text,1,v_subtotal,v_subtotal,v_user);
 update public.hospitality_guest_folios set subtotal_paise=subtotal_paise+v_subtotal,
  total_paise=total_paise+v_subtotal,updated_at=now()
 where restaurant_id=p_restaurant_id and id=v_folio;
 return v_order;
end;
$$;
revoke all on function public.place_hospitality_room_service_order(uuid,uuid,jsonb,text) from public,anon;
grant execute on function public.place_hospitality_room_service_order(uuid,uuid,jsonb,text) to authenticated;

commit;
notify pgrst,'reload schema';
