-- DM-Direct: public customer ordering, server-priced checkout and payment lifecycle.
begin;

alter table public.delivery_orders
  alter column created_by drop not null,
  add column if not exists customer_idempotency_key text,
  add column if not exists payment_method text not null default 'cod'
    check(payment_method in ('cod','razorpay')),
  add column if not exists payment_status text not null default 'pending'
    check(payment_status in ('pending','authorized','captured','failed','refunded','partially_refunded')),
  add column if not exists customer_tracking_token_hash text,
  add column if not exists customer_notification_email text,
  add column if not exists tax_inclusive boolean not null default false;

create unique index if not exists delivery_orders_direct_idempotency_uidx
 on public.delivery_orders(restaurant_id,customer_idempotency_key)
 where customer_idempotency_key is not null;
create unique index if not exists delivery_orders_tracking_token_uidx
 on public.delivery_orders(customer_tracking_token_hash)
 where customer_tracking_token_hash is not null;

alter table public.delivery_order_items
 add column if not exists customizations jsonb not null default '[]'::jsonb
 check(jsonb_typeof(customizations)='array'),
 add column if not exists line_total_paise bigint;

create table if not exists public.direct_order_payment_attempts(
 id uuid primary key default gen_random_uuid(),
 restaurant_id uuid not null,
 delivery_order_id uuid not null,
 provider_key text not null default 'razorpay' check(provider_key='razorpay'),
 provider_order_id text,
 provider_payment_id text,
 idempotency_key text not null,
 amount_paise bigint not null check(amount_paise>0),
 currency_code char(3) not null default 'INR' check(currency_code='INR'),
 payment_status text not null default 'created' check(payment_status in ('created','authorized','captured','failed','refunded')),
 failure_code text,
 created_at timestamptz not null default now(),
 updated_at timestamptz not null default now(),
 unique(restaurant_id,idempotency_key),
 unique(restaurant_id,id),
 foreign key(restaurant_id,delivery_order_id) references public.delivery_orders(restaurant_id,id) on delete restrict
);
create unique index if not exists direct_payment_provider_order_uidx
 on public.direct_order_payment_attempts(provider_key,provider_order_id) where provider_order_id is not null;
create unique index if not exists direct_payment_provider_payment_uidx
 on public.direct_order_payment_attempts(provider_key,provider_payment_id) where provider_payment_id is not null;

alter table public.direct_order_payment_attempts enable row level security;
revoke all on public.direct_order_payment_attempts from anon,authenticated;
grant select on public.direct_order_payment_attempts to authenticated;
create policy direct_payment_attempts_admin_read on public.direct_order_payment_attempts
 for select to authenticated using(public.has_restaurant_role(restaurant_id,array['owner','manager']));

-- Keep the raw bearer token in a private table so idempotent retries can recover
-- the same tracking link without exposing it through delivery_orders or staff reads.
create table if not exists public.direct_order_tracking_secrets(
 restaurant_id uuid not null,
 delivery_order_id uuid not null,
 tracking_token text not null,
 created_at timestamptz not null default now(),
 primary key(restaurant_id,delivery_order_id),
 unique(tracking_token),
 foreign key(restaurant_id,delivery_order_id) references public.delivery_orders(restaurant_id,id) on delete cascade
);
alter table public.direct_order_tracking_secrets enable row level security;
revoke all on public.direct_order_tracking_secrets from public,anon,authenticated;

-- Public menu projection: only active/available items and active option groups/options are exposed.
create or replace function public.get_direct_order_menu(p_restaurant_id uuid)
returns jsonb language plpgsql stable security definer set search_path='' as $$
declare v_result jsonb;
begin
 if p_restaurant_id is null then raise exception 'restaurant_required' using errcode='22023'; end if;
 select jsonb_build_object(
  'restaurant_id',r.id,'restaurant_name',r.name,
  'categories',coalesce((select jsonb_agg(jsonb_build_object('id',c.id,'name',c.name,'sort_order',c.sort_order) order by c.sort_order,c.name)
   from public.menu_categories c where c.restaurant_id=r.id and coalesce(c.is_active,true)), '[]'::jsonb),
  'items',coalesce((select jsonb_agg(jsonb_build_object(
   'id',m.id,'category_id',m.category_id,'name',m.name,'description',coalesce(m.description,''),
   'price_paise',m.price_paise,'image_url',m.image_url,'is_vegetarian',coalesce(m.is_vegetarian,true),
   'groups',coalesce((select jsonb_agg(jsonb_build_object('id',g.id,'name',g.name,'option_type',g.option_type,
      'selection_mode',g.selection_mode,'is_required',g.is_required,'min_selections',g.min_selections,'max_selections',g.max_selections,
      'options',coalesce((select jsonb_agg(jsonb_build_object('id',o.id,'name',o.name,'price_delta_paise',o.price_delta_paise)
       order by o.sort_order,o.name) from public.menu_item_options o where o.restaurant_id=m.restaurant_id and o.option_group_id=g.id and o.is_active),'[]'::jsonb))
     order by g.sort_order,g.name) from public.menu_option_groups g where g.restaurant_id=m.restaurant_id and g.menu_item_id=m.id and g.is_active),'[]'::jsonb)
  ) order by m.name) from public.menu_items m where m.restaurant_id=r.id and m.is_available and (not m.inventory_enabled or m.stock_quantity_milli>0)), '[]'::jsonb),
  'zones',coalesce((select jsonb_agg(jsonb_build_object('id',z.id,'name',z.name,'postal_codes',z.postal_codes,
     'delivery_fee_paise',z.delivery_fee_paise,'minimum_order_paise',z.minimum_order_paise,
     'estimated_delivery_minutes',z.estimated_delivery_minutes) order by z.name)
    from public.delivery_zones z where z.restaurant_id=r.id and z.is_active),'[]'::jsonb)
 ) into v_result from public.restaurants r where r.id=p_restaurant_id and r.status='active';
 if v_result is null then raise exception 'restaurant_not_found' using errcode='P0002'; end if;
 return v_result;
end $$;
revoke all on function public.get_direct_order_menu(uuid) from public;
grant execute on function public.get_direct_order_menu(uuid) to anon,authenticated;

-- Creates COD orders and Razorpay payment-pending orders from the same server-priced snapshot.
-- Online payment intent is created by the trusted Edge Function after this RPC returns.
create or replace function public.create_direct_order(
 p_restaurant_id uuid,p_zone_id uuid,p_customer_name text,p_customer_phone text,p_customer_email text,
 p_delivery_address jsonb,p_delivery_instructions text,p_items jsonb,p_payment_method text,p_idempotency_key text
) returns table(delivery_order_id uuid,order_number bigint,total_paise integer,tracking_token text)
language plpgsql security definer set search_path='' as $$
declare
 v_zone public.delivery_zones%rowtype; v_id uuid; v_number bigint; v_existing uuid;
 v_subtotal bigint:=0; v_tax bigint:=0; v_fee integer; v_total bigint; v_postal text; v_line jsonb;
 v_item public.menu_items%rowtype; v_qty numeric; v_delta bigint; v_unit bigint; v_line_total bigint;
 v_selected integer; v_group record; v_options jsonb; v_token text;
begin
 if p_restaurant_id is null or p_zone_id is null or nullif(trim(coalesce(p_customer_name,'')),'') is null
  or char_length(p_customer_name)>160 or nullif(trim(coalesce(p_customer_phone,'')),'') is null
  or char_length(p_customer_phone)>40 or coalesce(jsonb_typeof(p_delivery_address),'')<>'object'
  or coalesce(jsonb_typeof(p_items),'')<>'array' or coalesce(jsonb_array_length(p_items),0) not between 1 and 50
  or coalesce(p_payment_method,'') not in ('cod','razorpay') or nullif(trim(coalesce(p_idempotency_key,'')),'') is null
  or char_length(p_idempotency_key)>120 then raise exception 'invalid_direct_order' using errcode='22023'; end if;
 perform pg_advisory_xact_lock(hashtextextended(p_restaurant_id::text||':direct:'||p_idempotency_key,0));
 select id into v_existing from public.delivery_orders where restaurant_id=p_restaurant_id and customer_idempotency_key=p_idempotency_key;
 if v_existing is not null then
  select d.id,d.order_number,d.total_paise into delivery_order_id,order_number,total_paise from public.delivery_orders d where d.id=v_existing and d.restaurant_id=p_restaurant_id;
  select s.tracking_token into tracking_token from public.direct_order_tracking_secrets s where s.restaurant_id=p_restaurant_id and s.delivery_order_id=v_existing;
  return next; return;
 end if;
 select * into v_zone from public.delivery_zones z where z.restaurant_id=p_restaurant_id and z.id=p_zone_id and z.is_active for share;
 if not found then raise exception 'delivery_zone_unavailable' using errcode='P0002'; end if;
 v_postal:=nullif(regexp_replace(coalesce(p_delivery_address->>'postal_code',''),'\s','','g'),'');
 if cardinality(v_zone.postal_codes)>0 and (v_postal is null or not(v_postal=any(v_zone.postal_codes))) then
  raise exception 'delivery_address_outside_service_area' using errcode='22023'; end if;
 for v_line in select value from jsonb_array_elements(p_items) loop
  if coalesce(v_line->>'menu_item_id','') !~* '^[0-9a-f-]{36}$' or coalesce(v_line->>'quantity','') !~ '^[1-9][0-9]{0,2}$' then
   raise exception 'invalid_direct_order_item' using errcode='22023'; end if;
  v_qty:=(v_line->>'quantity')::numeric;
  select * into v_item from public.menu_items m where m.restaurant_id=p_restaurant_id and m.id=(v_line->>'menu_item_id')::uuid and m.is_available for share;
  if not found then raise exception 'menu_item_unavailable' using errcode='55000'; end if;
  if v_item.inventory_enabled and v_item.stock_quantity_milli<round(v_qty*1000)::bigint then
   raise exception 'menu_item_insufficient_stock' using errcode='55000'; end if;
  if exists(select 1 from public.recipe_components rc join public.ingredients ing
   on ing.restaurant_id=rc.restaurant_id and ing.id=rc.ingredient_id and ing.is_active
   where rc.restaurant_id=p_restaurant_id and rc.menu_item_id=v_item.id
    and ing.stock_quantity_milli<round(v_qty*rc.quantity_per_menu_unit_milli)::bigint) then
   raise exception 'menu_ingredient_insufficient_stock' using errcode='55000'; end if;
  v_delta:=0;
  if jsonb_typeof(coalesce(v_line->'option_ids','[]'::jsonb))<>'array' or jsonb_array_length(coalesce(v_line->'option_ids','[]'::jsonb))>20 then
   raise exception 'invalid_direct_order_options' using errcode='22023'; end if;
  if exists(select 1 from jsonb_array_elements_text(coalesce(v_line->'option_ids','[]'::jsonb)) x where x !~* '^[0-9a-f-]{36}$') then
   raise exception 'invalid_direct_order_options' using errcode='22023'; end if;
  if (select count(*) from jsonb_array_elements_text(coalesce(v_line->'option_ids','[]'::jsonb))) <>
     (select count(distinct x) from jsonb_array_elements_text(coalesce(v_line->'option_ids','[]'::jsonb)) x) then raise exception 'duplicate_direct_order_option' using errcode='22023'; end if;
  for v_group in select g.* from public.menu_option_groups g where g.restaurant_id=p_restaurant_id and g.menu_item_id=v_item.id and g.is_active loop
   select count(*) into v_selected from public.menu_item_options o where o.restaurant_id=p_restaurant_id and o.menu_item_id=v_item.id and o.option_group_id=v_group.id and o.is_active
    and o.id in(select x::uuid from jsonb_array_elements_text(coalesce(v_line->'option_ids','[]'::jsonb)) x);
   if v_selected<v_group.min_selections or v_selected>v_group.max_selections or (v_group.is_required and v_selected=0) then
    raise exception 'invalid_direct_order_option_group:%',v_group.name using errcode='22023'; end if;
  end loop;
  if exists(select 1 from jsonb_array_elements_text(coalesce(v_line->'option_ids','[]'::jsonb)) x
   left join public.menu_item_options o on o.id=x::uuid and o.restaurant_id=p_restaurant_id and o.menu_item_id=v_item.id and o.is_active
   left join public.menu_option_groups g on g.id=o.option_group_id and g.restaurant_id=p_restaurant_id and g.is_active
   where o.id is null or g.id is null) then raise exception 'direct_order_option_unavailable' using errcode='55000'; end if;
  select coalesce(sum(o.price_delta_paise),0) into v_delta from public.menu_item_options o
   where o.restaurant_id=p_restaurant_id and o.menu_item_id=v_item.id and o.is_active
    and o.id in(select x::uuid from jsonb_array_elements_text(coalesce(v_line->'option_ids','[]'::jsonb)) x);
  v_unit:=v_item.price_paise+v_delta;
  if v_unit<0 or v_unit>100000000 then raise exception 'invalid_direct_order_price' using errcode='22023'; end if;
  v_line_total:=round(v_unit*v_qty);
  v_tax:=v_tax+round(v_line_total*v_item.tax_rate_basis_points/10000.0);
  v_subtotal:=v_subtotal+v_line_total;
  if v_subtotal>100000000 then raise exception 'direct_order_total_too_large' using errcode='22003'; end if;
 end loop;
 if v_subtotal<v_zone.minimum_order_paise then raise exception 'delivery_minimum_order_not_met' using errcode='22023'; end if;
 v_fee:=v_zone.delivery_fee_paise; v_total:=v_subtotal+v_tax+v_fee;
 if v_total>2147483647 then raise exception 'direct_order_total_out_of_range' using errcode='22003'; end if;
 v_token:=encode(extensions.gen_random_bytes(32),'hex');
 insert into public.delivery_orders(restaurant_id,zone_id,source,status,customer_name,customer_phone,customer_email,
  delivery_address,delivery_instructions,outlet_name,subtotal_paise,tax_paise,discount_paise,delivery_fee_paise,total_paise,
  created_by,customer_idempotency_key,payment_method,payment_status,customer_tracking_token_hash,promised_at)
 values(p_restaurant_id,p_zone_id,'direct','pending',trim(p_customer_name),trim(p_customer_phone),
  nullif(trim(coalesce(p_customer_email,'')),''),p_delivery_address,left(coalesce(p_delivery_instructions,''),500),
  (select r.name from public.restaurants r where r.id=p_restaurant_id),v_subtotal::integer,v_tax::integer,0,v_fee,v_total::integer,
  auth.uid(),trim(p_idempotency_key),p_payment_method,
  case when p_payment_method='cod' then 'pending' else 'pending' end,encode(extensions.digest(v_token,'sha256'),'hex'),
  now()+make_interval(mins=>v_zone.estimated_delivery_minutes))
 returning id,delivery_orders.order_number into v_id,v_number;
 insert into public.direct_order_tracking_secrets(restaurant_id,delivery_order_id,tracking_token) values(p_restaurant_id,v_id,v_token);
 for v_line in select value from jsonb_array_elements(p_items) loop
  select * into v_item from public.menu_items m where m.restaurant_id=p_restaurant_id and m.id=(v_line->>'menu_item_id')::uuid;
  select coalesce(sum(o.price_delta_paise),0) into v_delta from public.menu_item_options o where o.restaurant_id=p_restaurant_id and o.menu_item_id=v_item.id and o.is_active
   and o.id in(select x::uuid from jsonb_array_elements_text(coalesce(v_line->'option_ids','[]'::jsonb)) x);
  v_unit:=v_item.price_paise+v_delta; v_line_total:=round(v_unit*(v_line->>'quantity')::numeric);
  select coalesce(jsonb_agg(jsonb_build_object('id',o.id,'name',o.name,'option_type',o.option_type,'price_delta_paise',o.price_delta_paise) order by o.sort_order,o.name),'[]'::jsonb)
   into v_options from public.menu_item_options o where o.restaurant_id=p_restaurant_id and o.menu_item_id=v_item.id and o.is_active
   and o.id in(select x::uuid from jsonb_array_elements_text(coalesce(v_line->'option_ids','[]'::jsonb)) x);
  insert into public.delivery_order_items(restaurant_id,delivery_order_id,menu_item_id,item_name,quantity,unit_price_paise,notes,customizations,line_total_paise)
  values(p_restaurant_id,v_id,v_item.id,v_item.name,(v_line->>'quantity')::numeric,v_unit::integer,left(coalesce(v_line->>'notes',''),500),v_options,v_line_total);
 end loop;
 delivery_order_id:=v_id; order_number:=v_number; total_paise:=v_total::integer; tracking_token:=v_token;
 return next;
end $$;
revoke all on function public.create_direct_order(uuid,uuid,text,text,text,jsonb,text,jsonb,text,text) from public;
grant execute on function public.create_direct_order(uuid,uuid,text,text,text,jsonb,text,jsonb,text,text) to anon,authenticated;

-- Public tracking endpoint requires the high-entropy unguessable token; only safe fields leave the database.
create or replace function public.get_direct_order_tracking(p_tracking_token text)
returns jsonb language plpgsql stable security definer set search_path='' as $$
declare v_result jsonb;
begin
 if length(coalesce(p_tracking_token,''))<48 or length(p_tracking_token)>128 then raise exception 'invalid_tracking_token' using errcode='22023'; end if;
 select jsonb_build_object('order_number',d.order_number,'status',d.status,'payment_status',d.payment_status,'promised_at',d.promised_at,
  'created_at',d.created_at,'updated_at',d.updated_at,'items',(select coalesce(jsonb_agg(jsonb_build_object('name',i.item_name,'quantity',i.quantity,'customizations',i.customizations) order by i.created_at),'[]'::jsonb)
    from public.delivery_order_items i where i.restaurant_id=d.restaurant_id and i.delivery_order_id=d.id))
 into v_result from public.delivery_orders d where d.customer_tracking_token_hash=encode(extensions.digest(p_tracking_token,'sha256'),'hex');
 if v_result is null then raise exception 'tracking_order_not_found' using errcode='P0002'; end if;
 return v_result;
end $$;
revoke all on function public.get_direct_order_tracking(text) from public;
grant execute on function public.get_direct_order_tracking(text) to anon,authenticated;



-- Preserve the complete selected variant/add-on snapshot in the existing Billing POS item row.
create or replace function public.copy_direct_delivery_customizations_to_pos()
returns trigger language plpgsql security definer set search_path='' as $$
begin
 if new.sync_source_id like 'delivery:%:item:%' then
  update public.restaurant_order_items oi set options=coalesce(di.customizations,'[]'::jsonb)
  from public.delivery_orders d
  join public.delivery_order_items di on di.restaurant_id=d.restaurant_id and di.delivery_order_id=d.id
  where d.restaurant_id=new.restaurant_id
   and new.sync_source_id='delivery:'||d.id::text||':item:'||di.id::text
   and oi.restaurant_id=new.restaurant_id and oi.id=new.id;
 end if;
 return new;
end $$;
drop trigger if exists direct_delivery_customization_pos_projection on public.restaurant_order_items;
create trigger direct_delivery_customization_pos_projection
 after insert on public.restaurant_order_items for each row
 execute function public.copy_direct_delivery_customizations_to_pos();
revoke all on function public.copy_direct_delivery_customizations_to_pos() from public,anon,authenticated;

-- Audited, idempotent stock consumption when a direct order is successfully delivered.
create table if not exists public.direct_order_inventory_movements(
 id uuid primary key default gen_random_uuid(),
 restaurant_id uuid not null references public.restaurants(id) on delete restrict,
 delivery_order_id uuid not null,
 order_item_id uuid not null,
 inventory_type text not null check(inventory_type in ('menu_item','ingredient')),
 menu_item_id uuid,
 ingredient_id uuid,
 quantity_consumed_milli bigint not null check(quantity_consumed_milli>0),
 stock_before_milli bigint not null check(stock_before_milli>=0),
 stock_after_milli bigint not null check(stock_after_milli>=0),
 stock_shortfall_milli bigint not null default 0 check(stock_shortfall_milli>=0),
 created_at timestamptz not null default now(),
 unique(restaurant_id,delivery_order_id,order_item_id,inventory_type,menu_item_id,ingredient_id),
 foreign key(restaurant_id,delivery_order_id) references public.delivery_orders(restaurant_id,id) on delete restrict,
 foreign key(restaurant_id,order_item_id) references public.restaurant_order_items(restaurant_id,id) on delete restrict,
 foreign key(restaurant_id,menu_item_id) references public.menu_items(restaurant_id,id) on delete restrict,
 foreign key(restaurant_id,ingredient_id) references public.ingredients(restaurant_id,id) on delete restrict,
 check((inventory_type='menu_item' and menu_item_id is not null and ingredient_id is null)
    or (inventory_type='ingredient' and ingredient_id is not null and menu_item_id is null))
);
create index if not exists direct_order_inventory_history_idx
 on public.direct_order_inventory_movements(restaurant_id,delivery_order_id,created_at desc);
create unique index if not exists direct_order_inventory_idempotency_uidx
 on public.direct_order_inventory_movements(restaurant_id,delivery_order_id,order_item_id,inventory_type,
  coalesce(menu_item_id,'00000000-0000-0000-0000-000000000000'::uuid),
  coalesce(ingredient_id,'00000000-0000-0000-0000-000000000000'::uuid));
alter table public.direct_order_inventory_movements enable row level security;
revoke all on public.direct_order_inventory_movements from anon;
grant select on public.direct_order_inventory_movements to authenticated;
create policy direct_order_inventory_admin_read on public.direct_order_inventory_movements
 for select to authenticated using(public.has_restaurant_role(restaurant_id,array['owner','manager']));

create or replace function public.consume_direct_order_inventory_on_delivery()
returns trigger language plpgsql security definer set search_path='' as $$
declare v_item record; v_menu public.menu_items%rowtype; v_component record;
 v_qty bigint; v_after bigint; v_shortfall bigint;
begin
 if new.source<>'direct' or new.status<>'delivered' or old.status='delivered' or new.restaurant_order_id is null then return new; end if;
 for v_item in select oi.id,oi.menu_item_id,oi.quantity from public.restaurant_order_items oi
  where oi.restaurant_id=new.restaurant_id and oi.order_id=new.restaurant_order_id and oi.menu_item_id is not null
 loop
  select * into v_menu from public.menu_items m where m.restaurant_id=new.restaurant_id and m.id=v_item.menu_item_id for update;
  if not found then continue; end if;
  if v_menu.inventory_enabled then
   v_qty:=greatest(1,round(v_item.quantity*1000)::bigint);
   if not exists(select 1 from public.direct_order_inventory_movements x where x.restaurant_id=new.restaurant_id
    and x.delivery_order_id=new.id and x.order_item_id=v_item.id and x.inventory_type='menu_item'
    and x.menu_item_id=v_item.menu_item_id) then
    v_after:=greatest(0,v_menu.stock_quantity_milli-v_qty);
    v_shortfall:=greatest(0,v_qty-v_menu.stock_quantity_milli);
    update public.menu_items set stock_quantity_milli=v_after,updated_at=now()
     where restaurant_id=new.restaurant_id and id=v_item.menu_item_id;
    insert into public.direct_order_inventory_movements(restaurant_id,delivery_order_id,order_item_id,inventory_type,
     menu_item_id,quantity_consumed_milli,stock_before_milli,stock_after_milli,stock_shortfall_milli)
    values(new.restaurant_id,new.id,v_item.id,'menu_item',v_item.menu_item_id,v_qty,v_menu.stock_quantity_milli,v_after,v_shortfall)
    on conflict do nothing;
   end if;
  end if;
  for v_component in select rc.ingredient_id,rc.quantity_per_menu_unit_milli,i.stock_quantity_milli
   from public.recipe_components rc join public.ingredients i
    on i.restaurant_id=rc.restaurant_id and i.id=rc.ingredient_id and i.is_active
   where rc.restaurant_id=new.restaurant_id and rc.menu_item_id=v_item.menu_item_id
   for update of i
  loop
   v_qty:=greatest(1,round(v_item.quantity*v_component.quantity_per_menu_unit_milli)::bigint);
   if exists(select 1 from public.direct_order_inventory_movements x where x.restaurant_id=new.restaurant_id
    and x.delivery_order_id=new.id and x.order_item_id=v_item.id and x.inventory_type='ingredient'
    and x.ingredient_id=v_component.ingredient_id) then continue; end if;
   v_after:=greatest(0,v_component.stock_quantity_milli-v_qty);
   v_shortfall:=greatest(0,v_qty-v_component.stock_quantity_milli);
   update public.ingredients set stock_quantity_milli=v_after,updated_at=now()
    where restaurant_id=new.restaurant_id and id=v_component.ingredient_id;
   insert into public.direct_order_inventory_movements(restaurant_id,delivery_order_id,order_item_id,inventory_type,
    ingredient_id,quantity_consumed_milli,stock_before_milli,stock_after_milli,stock_shortfall_milli)
   values(new.restaurant_id,new.id,v_item.id,'ingredient',v_component.ingredient_id,v_qty,
    v_component.stock_quantity_milli,v_after,v_shortfall) on conflict do nothing;
  end loop;
 end loop;
 return new;
end $$;
drop trigger if exists direct_order_inventory_delivery_consumption on public.delivery_orders;
create trigger direct_order_inventory_delivery_consumption
 after update of status on public.delivery_orders for each row
 execute function public.consume_direct_order_inventory_on_delivery();
revoke all on function public.consume_direct_order_inventory_on_delivery() from public,anon,authenticated;

-- Never allow an unpaid Razorpay order to enter the restaurant acceptance/KOT lifecycle.
create or replace function public.guard_direct_order_payment_before_acceptance()
returns trigger language plpgsql security definer set search_path='' as $$
begin
 if new.source='direct' and new.payment_method='razorpay'
  and new.status in ('confirmed','preparing','ready','assigned','picked_up','delivered')
  and new.payment_status<>'captured' then
  raise exception 'direct_online_payment_not_verified' using errcode='55000';
 end if;
 return new;
end $$;
drop trigger if exists direct_order_verified_payment_gate on public.delivery_orders;
create trigger direct_order_verified_payment_gate before update of status on public.delivery_orders
 for each row execute function public.guard_direct_order_payment_before_acceptance();
revoke all on function public.guard_direct_order_payment_before_acceptance() from public,anon,authenticated;

-- Customer cancellation is token-authorized and limited to orders not yet in preparation.
create or replace function public.cancel_direct_order_by_token(p_tracking_token text,p_reason text default 'Customer requested cancellation')
returns jsonb language plpgsql security definer set search_path='' as $$
declare v_order public.delivery_orders%rowtype;
begin
 if length(coalesce(p_tracking_token,''))<48 or length(p_tracking_token)>128
  or nullif(trim(coalesce(p_reason,'')),'') is null or char_length(p_reason)>500 then
  raise exception 'invalid_direct_cancellation_request' using errcode='22023'; end if;
 select * into v_order from public.delivery_orders d
  where d.customer_tracking_token_hash=encode(extensions.digest(p_tracking_token,'sha256'),'hex') for update;
 if not found then raise exception 'tracking_order_not_found' using errcode='P0002'; end if;
 if v_order.source<>'direct' or v_order.status not in ('pending','confirmed') then
  raise exception 'direct_order_cannot_be_cancelled' using errcode='55000'; end if;
 update public.delivery_orders set status='cancelled',cancelled_at=now(),cancellation_reason=left(trim(p_reason),500),updated_at=now()
  where restaurant_id=v_order.restaurant_id and id=v_order.id;
 if v_order.restaurant_order_id is not null then
  update public.restaurant_orders set status='cancelled',updated_at=now()
   where restaurant_id=v_order.restaurant_id and id=v_order.restaurant_order_id
    and status not in ('completed','voided','cancelled');
 end if;
 return jsonb_build_object('cancelled',true,'payment_status',v_order.payment_status,'refund_required',v_order.payment_status='captured');
end $$;
revoke all on function public.cancel_direct_order_by_token(text,text) from public;
grant execute on function public.cancel_direct_order_by_token(text,text) to anon,authenticated;

-- Returns payment/refund context only to the unguessable customer tracking token.
create or replace function public.get_direct_order_refund_context(p_tracking_token text)
returns jsonb language plpgsql stable security definer set search_path='' as $$
declare v_result jsonb;
begin
 select jsonb_build_object('restaurant_id',d.restaurant_id,'delivery_order_id',d.id,'order_status',d.status,
   'payment_status',d.payment_status,'amount_paise',d.total_paise,'provider_payment_id',p.provider_payment_id)
 into v_result from public.delivery_orders d
 left join lateral(select dp.provider_payment_id from public.delivery_payments dp
   where dp.restaurant_id=d.restaurant_id and dp.delivery_order_id=d.id and dp.provider_key='razorpay'
    and dp.payment_status='captured' order by dp.created_at desc limit 1) p on true
 where d.source='direct' and d.customer_tracking_token_hash=encode(extensions.digest(coalesce(p_tracking_token,''),'sha256'),'hex');
 if v_result is null or v_result->>'order_status'<>'cancelled' then raise exception 'cancelled_direct_order_not_found' using errcode='P0002'; end if;
 return v_result;
end $$;
revoke all on function public.get_direct_order_refund_context(text) from public;
grant execute on function public.get_direct_order_refund_context(text) to anon,authenticated;

commit;
notify pgrst,'reload schema';