-- PR2 Inventory Automation: atomic sale consumption, waste, transfers, expiry, counts and valuation.
begin;

-- Expand the immutable ingredient ledger with operational movement types.
alter table public.ingredient_movements
  drop constraint if exists ingredient_movements_movement_type_check;
alter table public.ingredient_movements
  add constraint ingredient_movements_movement_type_check
  check (movement_type in ('opening','restock','adjustment','sale','sale_void','wastage','transfer_out','transfer_in','stock_count'));

alter table public.stock_movements
  drop constraint if exists stock_movements_movement_type_check;
alter table public.stock_movements
  add constraint stock_movements_movement_type_check
  check (movement_type in ('opening','restock','adjustment','sale','sale_void','wastage','transfer_out','transfer_in','stock_count'));

alter table public.ingredient_movements
  add column if not exists reference_id uuid,
  add column if not exists location_name text,
  add column if not exists menu_item_id uuid;
do $$
begin
 if not exists(select 1 from pg_constraint where conname='ingredient_movements_menu_item_tenant_fk'
   and conrelid='public.ingredient_movements'::regclass) then
  alter table public.ingredient_movements add constraint ingredient_movements_menu_item_tenant_fk
   foreign key(restaurant_id,menu_item_id) references public.menu_items(restaurant_id,id) on delete restrict;
 end if;
end $$;
alter table public.stock_movements
  add column if not exists location_name text;

create index if not exists ingredient_movements_reference_idx
  on public.ingredient_movements(restaurant_id,reference_id,created_at desc);
create index if not exists stock_movements_reference_idx
  on public.stock_movements(restaurant_id,reference_id,created_at desc);

-- Supplier-received ingredient lots preserve expiry and unit-cost traceability.
create table if not exists public.ingredient_purchase_lots (
  id uuid primary key default gen_random_uuid(),
  restaurant_id uuid not null references public.restaurants(id) on delete restrict,
  ingredient_id uuid not null,
  supplier_id uuid,
  invoice_number text not null check(char_length(trim(invoice_number)) between 1 and 80),
  lot_number text,
  quantity_received_milli bigint not null check(quantity_received_milli>0),
  quantity_remaining_milli bigint not null check(quantity_remaining_milli>=0 and quantity_remaining_milli<=quantity_received_milli),
  unit_cost_paise bigint not null default 0 check(unit_cost_paise>=0),
  received_at timestamptz not null default now(),
  expires_at date,
  idempotency_key text not null check(char_length(idempotency_key) between 8 and 160),
  received_by uuid not null default auth.uid() references auth.users(id),
  created_at timestamptz not null default now(),
  foreign key(restaurant_id,ingredient_id) references public.ingredients(restaurant_id,id) on delete restrict,
  foreign key(restaurant_id,supplier_id) references public.suppliers(restaurant_id,id) on delete restrict,
  unique(restaurant_id,id),
  unique(restaurant_id,idempotency_key)
);
create index if not exists ingredient_lots_expiry_idx
 on public.ingredient_purchase_lots(restaurant_id,expires_at)
 where quantity_remaining_milli>0 and expires_at is not null;

create table if not exists public.inventory_locations (
 id uuid primary key default gen_random_uuid(),
 restaurant_id uuid not null references public.restaurants(id) on delete restrict,
 name text not null check(char_length(trim(name)) between 1 and 100),
 location_type text not null default 'store' check(location_type in ('store','kitchen','outlet','warehouse')),
 is_active boolean not null default true,
 created_by uuid not null default auth.uid() references auth.users(id),
 created_at timestamptz not null default now(),
 unique(restaurant_id,id),
 unique(restaurant_id,name)
);
create table if not exists public.inventory_transfers (
 id uuid primary key default gen_random_uuid(),
 restaurant_id uuid not null references public.restaurants(id) on delete restrict,
 from_location_id uuid not null,
 to_location_id uuid not null,
 status text not null default 'completed' check(status in ('completed','cancelled')),
 idempotency_key text not null check(char_length(idempotency_key) between 8 and 160),
 reason text not null check(char_length(trim(reason)) between 1 and 500),
 transferred_by uuid not null default auth.uid() references auth.users(id),
 transferred_at timestamptz not null default now(),
 check(from_location_id<>to_location_id),
 foreign key(restaurant_id,from_location_id) references public.inventory_locations(restaurant_id,id),
 foreign key(restaurant_id,to_location_id) references public.inventory_locations(restaurant_id,id),
 unique(restaurant_id,id),
 unique(restaurant_id,idempotency_key)
);
create table if not exists public.inventory_transfer_lines (
 id uuid primary key default gen_random_uuid(),
 restaurant_id uuid not null,
 transfer_id uuid not null,
 ingredient_id uuid not null,
 quantity_milli bigint not null check(quantity_milli>0),
 foreign key(restaurant_id,transfer_id) references public.inventory_transfers(restaurant_id,id) on delete restrict,
 foreign key(restaurant_id,ingredient_id) references public.ingredients(restaurant_id,id) on delete restrict,
 unique(restaurant_id,id)
);
create index if not exists inventory_transfers_history_idx
 on public.inventory_transfers(restaurant_id,transferred_at desc);

alter table public.ingredient_purchase_lots enable row level security;
alter table public.inventory_locations enable row level security;
alter table public.inventory_transfers enable row level security;
alter table public.inventory_transfer_lines enable row level security;
revoke all on public.ingredient_purchase_lots,public.inventory_locations,
 public.inventory_transfers,public.inventory_transfer_lines from public,anon;
grant select on public.ingredient_purchase_lots,public.inventory_locations,
 public.inventory_transfers,public.inventory_transfer_lines to authenticated;
-- Explicitly override any project-wide default table grants for ledger-owned records.
revoke insert,update,delete,truncate,references,trigger on public.ingredient_purchase_lots,
 public.inventory_transfers,public.inventory_transfer_lines from authenticated;
revoke insert,update,delete,truncate,references,trigger on public.inventory_locations from authenticated;
grant insert,update on public.inventory_locations to authenticated;

drop policy if exists pr2_ingredient_lots_read on public.ingredient_purchase_lots;
create policy pr2_ingredient_lots_read on public.ingredient_purchase_lots for select to authenticated
 using(public.has_restaurant_role(restaurant_id,array['owner','manager']));
drop policy if exists pr2_inventory_locations_read on public.inventory_locations;
create policy pr2_inventory_locations_read on public.inventory_locations for select to authenticated
 using(public.is_restaurant_member(restaurant_id));
drop policy if exists pr2_inventory_locations_manage on public.inventory_locations;
create policy pr2_inventory_locations_manage on public.inventory_locations for all to authenticated
 using(public.has_restaurant_role(restaurant_id,array['owner','manager']))
 with check(public.has_restaurant_role(restaurant_id,array['owner','manager']));
drop policy if exists pr2_inventory_transfers_read on public.inventory_transfers;
create policy pr2_inventory_transfers_read on public.inventory_transfers for select to authenticated
 using(public.has_restaurant_role(restaurant_id,array['owner','manager']));
drop policy if exists pr2_inventory_transfer_lines_read on public.inventory_transfer_lines;
create policy pr2_inventory_transfer_lines_read on public.inventory_transfer_lines for select to authenticated
 using(public.has_restaurant_role(restaurant_id,array['owner','manager']));

-- A completed bill consumes tracked menu stock and recipe ingredients exactly once.
-- The trigger executes in the checkout transaction; any shortage aborts checkout and all payments.
create or replace function public.apply_inventory_for_completed_order()
returns trigger language plpgsql security definer set search_path='' as $$
declare
 v_line record;
 v_ingredient record;
 v_current bigint;
 v_after bigint;
 v_delta bigint;
 v_key text;
begin
 if new.status='completed' and old.status is distinct from 'completed' then
  for v_line in
   select oi.menu_item_id, sum(round(oi.quantity*1000))::bigint as quantity_milli
   from public.restaurant_order_items oi
   where oi.restaurant_id=new.restaurant_id and oi.order_id=new.id and oi.status<>'cancelled'
   group by oi.menu_item_id order by oi.menu_item_id
  loop
   -- Directly tracked saleable stock.
   update public.menu_items m
     set stock_quantity_milli=m.stock_quantity_milli-v_line.quantity_milli,updated_at=now()
     where m.restaurant_id=new.restaurant_id and m.id=v_line.menu_item_id
       and m.inventory_enabled and m.stock_quantity_milli>=v_line.quantity_milli;
   if not found and exists(select 1 from public.menu_items m where m.restaurant_id=new.restaurant_id
       and m.id=v_line.menu_item_id and m.inventory_enabled) then
     raise exception 'Insufficient menu-item stock for billing.' using errcode='23514';
   end if;
   if exists(select 1 from public.menu_items m where m.restaurant_id=new.restaurant_id
       and m.id=v_line.menu_item_id and m.inventory_enabled) then
    v_key:='order-sale-menu:'||new.id||':'||v_line.menu_item_id;
    insert into public.stock_movements(restaurant_id,menu_item_id,movement_type,quantity_delta_milli,
      stock_after_milli,reference_id,idempotency_key,reason,actor_user_id)
    select new.restaurant_id,m.id,'sale',-v_line.quantity_milli,m.stock_quantity_milli,new.id,
      v_key,'Billed order '||new.id,auth.uid()
    from public.menu_items m where m.restaurant_id=new.restaurant_id and m.id=v_line.menu_item_id
    on conflict(restaurant_id,idempotency_key) do nothing;
   end if;

   -- Recipe ingredients are deducted in deterministic lock order to avoid deadlocks.
   for v_ingredient in
    select rc.ingredient_id, round(sum(rc.quantity_per_menu_unit_milli::numeric*v_line.quantity_milli::numeric)/1000)::bigint as required_milli
    from public.recipe_components rc
    where rc.restaurant_id=new.restaurant_id and rc.menu_item_id=v_line.menu_item_id
    group by rc.ingredient_id order by rc.ingredient_id
   loop
    v_key:='order-sale-ing:'||new.id||':'||v_line.menu_item_id||':'||v_ingredient.ingredient_id;
    if exists(select 1 from public.ingredient_movements im where im.restaurant_id=new.restaurant_id and im.idempotency_key=v_key) then
      continue;
    end if;
    select i.stock_quantity_milli into v_current from public.ingredients i
      where i.restaurant_id=new.restaurant_id and i.id=v_ingredient.ingredient_id and i.is_active for update;
    if not found then raise exception 'A recipe ingredient is inactive or missing.' using errcode='23514'; end if;
    v_delta:=v_ingredient.required_milli;
    v_after:=v_current-v_delta;
    if v_after<0 then raise exception 'Insufficient ingredient stock to complete this bill.' using errcode='23514'; end if;
    update public.ingredients set stock_quantity_milli=v_after,updated_at=now()
      where restaurant_id=new.restaurant_id and id=v_ingredient.ingredient_id;
    insert into public.ingredient_movements(restaurant_id,ingredient_id,movement_type,
      quantity_delta_milli,stock_after_milli,idempotency_key,reason,actor_user_id,reference_id,menu_item_id)
    values(new.restaurant_id,v_ingredient.ingredient_id,'sale',-v_delta,v_after,v_key,
      'Recipe consumption for billed order '||new.id,auth.uid(),new.id,v_line.menu_item_id);
   end loop;
  end loop;
 elsif old.status='completed' and new.status in ('cancelled','voided') then
  -- Restore stock only for a full order void/cancellation. Partial refunds do not imply returned goods.
  for v_ingredient in
   select im.ingredient_id,im.menu_item_id,im.quantity_delta_milli
   from public.ingredient_movements im
   where im.restaurant_id=new.restaurant_id and im.reference_id=new.id and im.movement_type='sale'
   order by im.ingredient_id
  loop
   v_key:='order-sale-void-ing:'||new.id||':'||v_ingredient.menu_item_id||':'||v_ingredient.ingredient_id;
   if not exists(select 1 from public.ingredient_movements where restaurant_id=new.restaurant_id and idempotency_key=v_key) then
    update public.ingredients set stock_quantity_milli=stock_quantity_milli- v_ingredient.quantity_delta_milli,updated_at=now()
     where restaurant_id=new.restaurant_id and id=v_ingredient.ingredient_id;
    insert into public.ingredient_movements(restaurant_id,ingredient_id,movement_type,
     quantity_delta_milli,stock_after_milli,idempotency_key,reason,actor_user_id,reference_id,menu_item_id)
    select new.restaurant_id,v_ingredient.ingredient_id,'sale_void',-v_ingredient.quantity_delta_milli,
     i.stock_quantity_milli,v_key,'Full void of billed order '||new.id,auth.uid(),new.id,v_ingredient.menu_item_id
    from public.ingredients i where i.restaurant_id=new.restaurant_id and i.id=v_ingredient.ingredient_id;
   end if;
  end loop;
  for v_line in
   select sm.menu_item_id,sm.quantity_delta_milli
   from public.stock_movements sm where sm.restaurant_id=new.restaurant_id
    and sm.reference_id=new.id and sm.movement_type='sale'
  loop
   v_key:='order-sale-void-menu:'||new.id||':'||v_line.menu_item_id;
   if not exists(select 1 from public.stock_movements where restaurant_id=new.restaurant_id and idempotency_key=v_key) then
    update public.menu_items set stock_quantity_milli=stock_quantity_milli-v_line.quantity_delta_milli,updated_at=now()
     where restaurant_id=new.restaurant_id and id=v_line.menu_item_id;
    insert into public.stock_movements(restaurant_id,menu_item_id,movement_type,quantity_delta_milli,
      stock_after_milli,reference_id,idempotency_key,reason,actor_user_id)
    select new.restaurant_id,v_line.menu_item_id,'sale_void',-v_line.quantity_delta_milli,
      m.stock_quantity_milli,new.id,v_key,'Full void of billed order '||new.id,auth.uid()
    from public.menu_items m where m.restaurant_id=new.restaurant_id and m.id=v_line.menu_item_id;
   end if;
  end loop;
 end if;
 return new;
end $$;

drop trigger if exists restaurant_orders_inventory_completion on public.restaurant_orders;
create trigger restaurant_orders_inventory_completion
 after update of status on public.restaurant_orders
 for each row execute function public.apply_inventory_for_completed_order();

-- Controlled wastage entry for raw ingredients; negative movement and stock update are atomic.
create or replace function public.record_ingredient_wastage(
 p_restaurant_id uuid,p_ingredient_id uuid,p_quantity_milli bigint,p_reason text,p_idempotency_key text
) returns bigint language plpgsql security definer set search_path='' as $$
declare v_stock bigint;v_after bigint;v_user uuid:=auth.uid();
begin
 if v_user is null then raise exception 'Authentication required' using errcode='28000'; end if;
 if not public.has_restaurant_role(p_restaurant_id,array['owner','manager']) then raise exception 'Inventory management access required' using errcode='42501'; end if;
 if p_quantity_milli is null or p_quantity_milli<=0 or p_quantity_milli>1000000000
  or char_length(trim(coalesce(p_reason,''))) not between 1 and 500
  or char_length(trim(coalesce(p_idempotency_key,''))) not between 8 and 160 then raise exception 'Enter a valid wastage quantity, reason and reference.' using errcode='22023'; end if;
 if exists(select 1 from public.ingredient_movements where restaurant_id=p_restaurant_id and idempotency_key=p_idempotency_key) then
  if not exists(select 1 from public.ingredient_movements where restaurant_id=p_restaurant_id
    and idempotency_key=p_idempotency_key and ingredient_id=p_ingredient_id
    and movement_type='wastage' and quantity_delta_milli=-p_quantity_milli and reason=trim(p_reason)) then
   raise exception 'This idempotency key was already used for a different inventory movement.' using errcode='23505';
  end if;
  select stock_after_milli into v_after from public.ingredient_movements where restaurant_id=p_restaurant_id and idempotency_key=p_idempotency_key;
  return v_after;
 end if;
 select stock_quantity_milli into v_stock from public.ingredients where restaurant_id=p_restaurant_id and id=p_ingredient_id and is_active for update;
 if not found or v_stock<p_quantity_milli then raise exception 'Ingredient is missing or there is insufficient stock.' using errcode='23514'; end if;
 v_after:=v_stock-p_quantity_milli;
 update public.ingredients set stock_quantity_milli=v_after,updated_at=now() where restaurant_id=p_restaurant_id and id=p_ingredient_id;
 insert into public.ingredient_movements(restaurant_id,ingredient_id,movement_type,quantity_delta_milli,
  stock_after_milli,idempotency_key,reason,actor_user_id)
 values(p_restaurant_id,p_ingredient_id,'wastage',-p_quantity_milli,v_after,p_idempotency_key,trim(p_reason),v_user);
 return v_after;
end $$;
revoke all on function public.record_ingredient_wastage(uuid,uuid,bigint,text,text) from public,anon;
grant execute on function public.record_ingredient_wastage(uuid,uuid,bigint,text,text) to authenticated;

-- Record a supplier receipt for an ingredient, including lot expiry and cost.
create or replace function public.receive_ingredient_purchase(
 p_restaurant_id uuid,p_supplier_id uuid,p_ingredient_id uuid,p_invoice_number text,
 p_quantity_milli bigint,p_unit_cost_paise bigint,p_expires_at date,p_lot_number text,p_idempotency_key text
) returns uuid language plpgsql security definer set search_path='' as $$
declare v_user uuid:=auth.uid();v_lot uuid;v_stock bigint;v_after bigint;
begin
 if v_user is null then raise exception 'Authentication required' using errcode='28000'; end if;
 if not public.has_restaurant_role(p_restaurant_id,array['owner','manager']) then raise exception 'Purchase receiving access required' using errcode='42501'; end if;
 if p_quantity_milli is null or p_quantity_milli<=0 or p_unit_cost_paise is null or p_unit_cost_paise<0
  or char_length(trim(coalesce(p_invoice_number,''))) not between 1 and 80
  or char_length(trim(coalesce(p_idempotency_key,''))) not between 8 and 160
  or (p_expires_at is not null and p_expires_at<current_date) then raise exception 'Invalid ingredient receipt details.' using errcode='22023'; end if;
 select id into v_lot from public.ingredient_purchase_lots where restaurant_id=p_restaurant_id and invoice_number=trim(p_invoice_number) and ingredient_id=p_ingredient_id;
 if found then
  if exists(select 1 from public.ingredient_purchase_lots where restaurant_id=p_restaurant_id and idempotency_key=p_idempotency_key) then return v_lot; end if;
  raise exception 'This invoice has already been received for this ingredient.' using errcode='23505';
 end if;
 if not exists(select 1 from public.suppliers where restaurant_id=p_restaurant_id and id=p_supplier_id and is_active) then raise exception 'Choose an active supplier.' using errcode='22023'; end if;
 select stock_quantity_milli into v_stock from public.ingredients where restaurant_id=p_restaurant_id and id=p_ingredient_id and is_active for update;
 if not found then raise exception 'Ingredient is missing or inactive.' using errcode='P0002'; end if;
 v_after:=v_stock+p_quantity_milli;
 update public.ingredients set stock_quantity_milli=v_after,updated_at=now() where restaurant_id=p_restaurant_id and id=p_ingredient_id;
 insert into public.ingredient_purchase_lots(restaurant_id,ingredient_id,supplier_id,invoice_number,lot_number,
  quantity_received_milli,quantity_remaining_milli,unit_cost_paise,expires_at,idempotency_key,received_by)
 values(p_restaurant_id,p_ingredient_id,p_supplier_id,trim(p_invoice_number),nullif(trim(coalesce(p_lot_number,'')),''),
  p_quantity_milli,p_quantity_milli,p_unit_cost_paise,p_expires_at,p_idempotency_key,v_user) returning id into v_lot;
 insert into public.ingredient_movements(restaurant_id,ingredient_id,movement_type,quantity_delta_milli,
  stock_after_milli,idempotency_key,reason,actor_user_id,reference_id)
 values(p_restaurant_id,p_ingredient_id,'restock',p_quantity_milli,v_after,p_idempotency_key,
  'Supplier invoice '||trim(p_invoice_number),v_user,v_lot);
 return v_lot;
end $$;
revoke all on function public.receive_ingredient_purchase(uuid,uuid,uuid,text,bigint,bigint,date,text,text) from public,anon;
grant execute on function public.receive_ingredient_purchase(uuid,uuid,uuid,text,bigint,bigint,date,text,text) to authenticated;

-- Physical count reconciles the recorded balance to the counted quantity, never below zero.
create or replace function public.post_ingredient_stock_count(
 p_restaurant_id uuid,p_ingredient_id uuid,p_counted_quantity_milli bigint,p_reason text,p_idempotency_key text
) returns bigint language plpgsql security definer set search_path='' as $$
declare v_current bigint;v_delta bigint;v_after bigint;
begin
 if auth.uid() is null then raise exception 'Authentication required' using errcode='28000'; end if;
 if not public.has_restaurant_role(p_restaurant_id,array['owner','manager']) then raise exception 'Stock-count access required' using errcode='42501'; end if;
 if p_counted_quantity_milli is null or p_counted_quantity_milli<0 or char_length(trim(coalesce(p_reason,''))) not between 1 and 500
  or char_length(trim(coalesce(p_idempotency_key,''))) not between 8 and 160 then raise exception 'Enter a valid physical count and reason.' using errcode='22023'; end if;
 select stock_quantity_milli into v_current from public.ingredients where restaurant_id=p_restaurant_id and id=p_ingredient_id and is_active for update;
 if not found then raise exception 'Ingredient not found.' using errcode='P0002'; end if;
 v_delta:=p_counted_quantity_milli-v_current;
 if v_delta=0 then return v_current; end if;
 v_after:=p_counted_quantity_milli;
 update public.ingredients set stock_quantity_milli=v_after,updated_at=now() where restaurant_id=p_restaurant_id and id=p_ingredient_id;
 insert into public.ingredient_movements(restaurant_id,ingredient_id,movement_type,quantity_delta_milli,
  stock_after_milli,idempotency_key,reason,actor_user_id)
 values(p_restaurant_id,p_ingredient_id,'stock_count',v_delta,v_after,p_idempotency_key,trim(p_reason),auth.uid());
 return v_after;
end $$;
revoke all on function public.post_ingredient_stock_count(uuid,uuid,bigint,text,text) from public,anon;
grant execute on function public.post_ingredient_stock_count(uuid,uuid,bigint,text,text) to authenticated;

-- Inter-store transfers are neutral to restaurant-wide quantity and are represented by paired ledger rows.
create or replace function public.transfer_ingredient_stock(
 p_restaurant_id uuid,p_ingredient_id uuid,p_from_location_id uuid,p_to_location_id uuid,
 p_quantity_milli bigint,p_reason text,p_idempotency_key text
) returns uuid language plpgsql security definer set search_path='' as $$
declare v_user uuid:=auth.uid();v_id uuid;v_stock bigint;
begin
 if v_user is null then raise exception 'Authentication required' using errcode='28000'; end if;
 if not public.has_restaurant_role(p_restaurant_id,array['owner','manager']) then raise exception 'Stock transfer access required' using errcode='42501'; end if;
 if p_from_location_id=p_to_location_id or p_quantity_milli is null or p_quantity_milli<=0
  or char_length(trim(coalesce(p_reason,''))) not between 1 and 500
  or char_length(trim(coalesce(p_idempotency_key,''))) not between 8 and 160 then raise exception 'Invalid stock transfer.' using errcode='22023'; end if;
 select id into v_id from public.inventory_transfers where restaurant_id=p_restaurant_id and idempotency_key=p_idempotency_key;
 if found then
  if not exists(select 1 from public.inventory_transfers t join public.inventory_transfer_lines l
    on l.restaurant_id=t.restaurant_id and l.transfer_id=t.id
    where t.restaurant_id=p_restaurant_id and t.id=v_id and t.from_location_id=p_from_location_id
      and t.to_location_id=p_to_location_id and t.reason=trim(p_reason)
      and l.ingredient_id=p_ingredient_id and l.quantity_milli=p_quantity_milli) then
   raise exception 'This idempotency key was already used for a different transfer.' using errcode='23505';
  end if;
  return v_id;
 end if;
 if not exists(select 1 from public.inventory_locations where restaurant_id=p_restaurant_id and id=p_from_location_id and is_active)
  or not exists(select 1 from public.inventory_locations where restaurant_id=p_restaurant_id and id=p_to_location_id and is_active) then raise exception 'Choose two active inventory locations.' using errcode='22023'; end if;
 select stock_quantity_milli into v_stock from public.ingredients where restaurant_id=p_restaurant_id and id=p_ingredient_id and is_active for update;
 if not found or v_stock<p_quantity_milli then raise exception 'Insufficient ingredient stock for transfer.' using errcode='23514'; end if;
 insert into public.inventory_transfers(restaurant_id,from_location_id,to_location_id,idempotency_key,reason,transferred_by)
 values(p_restaurant_id,p_from_location_id,p_to_location_id,p_idempotency_key,trim(p_reason),v_user) returning id into v_id;
 insert into public.inventory_transfer_lines(restaurant_id,transfer_id,ingredient_id,quantity_milli)
 values(p_restaurant_id,v_id,p_ingredient_id,p_quantity_milli);
 insert into public.ingredient_movements(restaurant_id,ingredient_id,movement_type,quantity_delta_milli,
  stock_after_milli,idempotency_key,reason,actor_user_id,reference_id,location_name)
 select p_restaurant_id,p_ingredient_id,'transfer_out',-p_quantity_milli,v_stock,
  'transfer-out:'||v_id||':'||p_ingredient_id,'Transfer to '||l.name,v_user,v_id,l.name
 from public.inventory_locations l where l.restaurant_id=p_restaurant_id and l.id=p_from_location_id;
 insert into public.ingredient_movements(restaurant_id,ingredient_id,movement_type,quantity_delta_milli,
  stock_after_milli,idempotency_key,reason,actor_user_id,reference_id,location_name)
 select p_restaurant_id,p_ingredient_id,'transfer_in',p_quantity_milli,v_stock,
  'transfer-in:'||v_id||':'||p_ingredient_id,'Transfer from '||l.name,v_user,v_id,l.name
 from public.inventory_locations l where l.restaurant_id=p_restaurant_id and l.id=p_to_location_id;
 return v_id;
end $$;
revoke all on function public.transfer_ingredient_stock(uuid,uuid,uuid,uuid,bigint,text,text) from public,anon;
grant execute on function public.transfer_ingredient_stock(uuid,uuid,uuid,uuid,bigint,text,text) to authenticated;

-- Inventory valuation and actionable alerts.
create or replace view public.inventory_ingredient_status with (security_invoker=true) as
select i.restaurant_id,i.id as ingredient_id,i.name,i.unit_code,i.stock_quantity_milli,
 i.low_stock_threshold_milli,
 (i.stock_quantity_milli<=i.low_stock_threshold_milli) as is_low_stock,
 coalesce(l.unit_cost_paise,0) as latest_unit_cost_paise,
 (i.stock_quantity_milli::numeric/1000)*coalesce(l.unit_cost_paise,0)/100 as estimated_value_rupees,
 (select min(expires_at) from public.ingredient_purchase_lots x
   where x.restaurant_id=i.restaurant_id and x.ingredient_id=i.id and x.quantity_remaining_milli>0) as next_expiry
from public.ingredients i
left join lateral(select unit_cost_paise from public.ingredient_purchase_lots x
 where x.restaurant_id=i.restaurant_id and x.ingredient_id=i.id
 order by x.received_at desc limit 1) l on true
where i.is_active;
grant select on public.inventory_ingredient_status to authenticated;

create or replace view public.inventory_expiry_alerts with (security_invoker=true) as
select l.restaurant_id,l.id as lot_id,l.ingredient_id,i.name as ingredient_name,l.lot_number,
 l.quantity_remaining_milli,l.expires_at,(l.expires_at-current_date) as days_to_expiry,
 case when l.expires_at<current_date then 'expired'
      when l.expires_at<=current_date+7 then 'expiring_soon' else 'upcoming' end as alert_status
from public.ingredient_purchase_lots l join public.ingredients i
 on i.restaurant_id=l.restaurant_id and i.id=l.ingredient_id
where l.quantity_remaining_milli>0 and l.expires_at is not null
 and l.expires_at<=current_date+30;
grant select on public.inventory_expiry_alerts to authenticated;

commit;
notify pgrst,'reload schema';
