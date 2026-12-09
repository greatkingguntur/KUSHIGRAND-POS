-- Master POS inventory, ingredients and recipes (tenant-scoped).
begin;

alter table public.menu_items
  add column if not exists inventory_enabled boolean not null default false,
  add column if not exists stock_quantity_milli bigint not null default 0 check (stock_quantity_milli >= 0),
  add column if not exists low_stock_threshold_milli bigint not null default 0 check (low_stock_threshold_milli >= 0);

create table if not exists public.ingredients (
  id uuid primary key default gen_random_uuid(),
  restaurant_id uuid not null references public.restaurants(id) on delete restrict,
  name text not null check (char_length(trim(name)) between 1 and 120),
  unit_code text not null check (unit_code in ('g','ml','each')),
  stock_quantity_milli bigint not null default 0 check (stock_quantity_milli >= 0),
  low_stock_threshold_milli bigint not null default 0 check (low_stock_threshold_milli >= 0),
  is_active boolean not null default true,
  created_by uuid not null default auth.uid() references auth.users(id),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (restaurant_id,id),
  unique (restaurant_id,name)
);
create index if not exists ingredients_low_stock_idx
  on public.ingredients(restaurant_id,is_active,stock_quantity_milli,low_stock_threshold_milli);

create table if not exists public.ingredient_movements (
  id uuid primary key default gen_random_uuid(),
  restaurant_id uuid not null references public.restaurants(id) on delete restrict,
  ingredient_id uuid not null,
  movement_type text not null check (movement_type in ('opening','restock','adjustment')),
  quantity_delta_milli bigint not null check (quantity_delta_milli <> 0),
  stock_after_milli bigint not null check (stock_after_milli >= 0),
  idempotency_key text not null check (char_length(idempotency_key) between 8 and 160),
  reason text not null check (char_length(trim(reason)) between 1 and 500),
  actor_user_id uuid not null default auth.uid() references auth.users(id),
  created_at timestamptz not null default now(),
  unique (restaurant_id,id),
  unique (restaurant_id,idempotency_key),
  foreign key (restaurant_id,ingredient_id) references public.ingredients(restaurant_id,id) on delete restrict
);
create index if not exists ingredient_movements_history_idx
  on public.ingredient_movements(restaurant_id,ingredient_id,created_at desc);

create table if not exists public.recipe_components (
  id uuid primary key default gen_random_uuid(),
  restaurant_id uuid not null references public.restaurants(id) on delete restrict,
  menu_item_id uuid not null,
  ingredient_id uuid not null,
  quantity_per_menu_unit_milli bigint not null check (quantity_per_menu_unit_milli > 0),
  created_at timestamptz not null default now(),
  unique (restaurant_id,id),
  unique (restaurant_id,menu_item_id,ingredient_id),
  foreign key (restaurant_id,menu_item_id) references public.menu_items(restaurant_id,id) on delete cascade,
  foreign key (restaurant_id,ingredient_id) references public.ingredients(restaurant_id,id) on delete restrict
);
create index if not exists recipe_components_menu_idx
  on public.recipe_components(restaurant_id,menu_item_id);

alter table public.ingredients enable row level security;
alter table public.ingredient_movements enable row level security;
alter table public.recipe_components enable row level security;
revoke all on public.ingredients, public.ingredient_movements, public.recipe_components from anon;
grant select,insert,update,delete on public.ingredients, public.ingredient_movements, public.recipe_components to authenticated;

drop policy if exists "ingredients read members" on public.ingredients;
create policy "ingredients read members" on public.ingredients for select to authenticated
  using (public.is_restaurant_member(restaurant_id));
drop policy if exists "ingredients manage admins" on public.ingredients;
create policy "ingredients manage admins" on public.ingredients for all to authenticated
  using (public.has_restaurant_role(restaurant_id,array['owner','manager']))
  with check (public.has_restaurant_role(restaurant_id,array['owner','manager']));

drop policy if exists "ingredient movements read managers" on public.ingredient_movements;
create policy "ingredient movements read managers" on public.ingredient_movements for select to authenticated
  using (public.has_restaurant_role(restaurant_id,array['owner','manager']));
drop policy if exists "ingredient movements create managers" on public.ingredient_movements;
create policy "ingredient movements create managers" on public.ingredient_movements for insert to authenticated
  with check (public.has_restaurant_role(restaurant_id,array['owner','manager']) and actor_user_id=auth.uid());

drop policy if exists "recipe components read members" on public.recipe_components;
create policy "recipe components read members" on public.recipe_components for select to authenticated
  using (public.is_restaurant_member(restaurant_id));
drop policy if exists "recipe components manage admins" on public.recipe_components;
create policy "recipe components manage admins" on public.recipe_components for all to authenticated
  using (public.has_restaurant_role(restaurant_id,array['owner','manager']))
  with check (public.has_restaurant_role(restaurant_id,array['owner','manager']));

create or replace function public.adjust_ingredient_stock(
  p_restaurant_id uuid, p_ingredient_id uuid, p_delta_milli bigint,
  p_reason text, p_idempotency_key text
) returns bigint
language plpgsql security invoker set search_path=public
as $$
declare v_current bigint; v_after bigint; v_existing public.ingredient_movements%rowtype;
begin
  if not public.has_restaurant_role(p_restaurant_id,array['owner','manager']) then
    raise exception 'You do not have permission to adjust ingredient stock.';
  end if;
  if p_delta_milli=0 or length(trim(coalesce(p_reason,''))) not between 1 and 500
     or length(trim(coalesce(p_idempotency_key,''))) not between 8 and 160 then
    raise exception 'Enter a non-zero quantity, a reason and a valid idempotency key.';
  end if;
  select * into v_existing from public.ingredient_movements
    where restaurant_id=p_restaurant_id and idempotency_key=p_idempotency_key;
  if found then
    if v_existing.ingredient_id<>p_ingredient_id or v_existing.quantity_delta_milli<>p_delta_milli
       or v_existing.reason<>trim(p_reason) then
      raise exception 'This idempotency key was already used for a different movement.';
    end if;
    return v_existing.stock_after_milli;
  end if;
  select stock_quantity_milli into v_current from public.ingredients
    where restaurant_id=p_restaurant_id and id=p_ingredient_id and is_active for update;
  if not found then raise exception 'Ingredient is missing or inactive.'; end if;
  v_after:=v_current+p_delta_milli;
  if v_after<0 then raise exception 'Insufficient ingredient stock.'; end if;
  update public.ingredients set stock_quantity_milli=v_after,updated_at=now()
    where restaurant_id=p_restaurant_id and id=p_ingredient_id;
  insert into public.ingredient_movements(
    restaurant_id,ingredient_id,movement_type,quantity_delta_milli,stock_after_milli,
    idempotency_key,reason,actor_user_id
  ) values (
    p_restaurant_id,p_ingredient_id,
    case when p_delta_milli>0 then 'restock' else 'adjustment' end,
    p_delta_milli,v_after,p_idempotency_key,trim(p_reason),auth.uid()
  );
  return v_after;
end $$;
revoke all on function public.adjust_ingredient_stock(uuid,uuid,bigint,text,text) from public,anon;
grant execute on function public.adjust_ingredient_stock(uuid,uuid,bigint,text,text) to authenticated;

commit;
