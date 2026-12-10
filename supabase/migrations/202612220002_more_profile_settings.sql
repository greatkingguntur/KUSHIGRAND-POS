begin;
-- Web POS-only settings. These tables are intentionally separate from Android app settings.
create table if not exists public.web_pos_restaurant_profiles (
 restaurant_id uuid primary key references public.restaurants(id) on delete cascade,
 display_name text not null check(char_length(trim(display_name)) between 1 and 160),
 phone text,email text,address text,
 business_type text not null default 'full_service' check(business_type in ('full_service','quick_service','cafe','bakery_sweets','cloud_kitchen','catering','other')),
 gstin text,gst_treatment text not null default 'not_registered' check(gst_treatment in ('not_registered','restaurant_5','specified_premises_18','exempt')),
 tax_mode text not null default 'exclusive' check(tax_mode in ('inclusive','exclusive')),
 updated_by uuid not null default auth.uid() references auth.users(id),updated_at timestamptz not null default now()
);
alter table public.web_pos_restaurant_profiles
 add column if not exists updated_by uuid default auth.uid() references auth.users(id);
alter table public.web_pos_restaurant_profiles enable row level security;
revoke all on public.web_pos_restaurant_profiles from anon;
grant select,insert,update on public.web_pos_restaurant_profiles to authenticated;
drop policy if exists web_pos_profile_read on public.web_pos_restaurant_profiles;
create policy web_pos_profile_read on public.web_pos_restaurant_profiles for select to authenticated using(public.is_restaurant_member(restaurant_id));
drop policy if exists web_pos_profile_write on public.web_pos_restaurant_profiles;
create policy web_pos_profile_write on public.web_pos_restaurant_profiles for all to authenticated using(public.has_restaurant_role(restaurant_id,array['owner','manager'])) with check(public.has_restaurant_role(restaurant_id,array['owner','manager']) and updated_by=auth.uid());

create table if not exists public.web_pos_settings (
 restaurant_id uuid primary key references public.restaurants(id) on delete cascade,
 receipt_footer text not null default '' check(char_length(receipt_footer)<=500),
 timezone text not null default 'Asia/Kolkata',
 default_order_type text not null default 'dine_in' check(default_order_type in ('dine_in','pickup','delivery')),
 require_table_for_dine_in boolean not null default true,
 updated_by uuid not null default auth.uid() references auth.users(id),updated_at timestamptz not null default now()
);
alter table public.web_pos_settings
 add column if not exists updated_by uuid default auth.uid() references auth.users(id);
alter table public.web_pos_settings enable row level security;
revoke all on public.web_pos_settings from anon;
grant select,insert,update on public.web_pos_settings to authenticated;
drop policy if exists web_pos_settings_read on public.web_pos_settings;
create policy web_pos_settings_read on public.web_pos_settings for select to authenticated using(public.is_restaurant_member(restaurant_id));
drop policy if exists web_pos_settings_write on public.web_pos_settings;
create policy web_pos_settings_write on public.web_pos_settings for all to authenticated using(public.has_restaurant_role(restaurant_id,array['owner','manager'])) with check(public.has_restaurant_role(restaurant_id,array['owner','manager']) and updated_by=auth.uid());

-- Web-specific ingredient inventory and recipes; Android inventory remains untouched.
create table if not exists public.web_pos_ingredients (
 id uuid primary key default gen_random_uuid(),restaurant_id uuid not null references public.restaurants(id) on delete cascade,
 name text not null check(char_length(trim(name)) between 1 and 120),unit_code text not null check(unit_code in ('g','ml','each')),
 stock_quantity_milli bigint not null default 0 check(stock_quantity_milli>=0),
 low_stock_threshold_milli bigint not null default 0 check(low_stock_threshold_milli>=0),
 is_active boolean not null default true,created_at timestamptz not null default now(),updated_at timestamptz not null default now(),
 unique(restaurant_id,id),unique(restaurant_id,name)
);
create table if not exists public.web_pos_recipe_components (
 id uuid primary key default gen_random_uuid(),restaurant_id uuid not null references public.restaurants(id) on delete cascade,
 menu_item_id uuid not null references public.menu_items(id) on delete cascade,
 ingredient_id uuid not null,
 quantity_per_menu_unit_milli bigint not null check(quantity_per_menu_unit_milli>0),
 created_at timestamptz not null default now(),
 unique(restaurant_id,menu_item_id,ingredient_id),
 foreign key(restaurant_id,ingredient_id) references public.web_pos_ingredients(restaurant_id,id) on delete cascade
);
create table if not exists public.web_pos_stock_movements (
 id uuid primary key default gen_random_uuid(),restaurant_id uuid not null references public.restaurants(id) on delete cascade,
 ingredient_id uuid not null,quantity_delta_milli bigint not null check(quantity_delta_milli<>0),
 movement_type text not null check(movement_type in ('opening','adjustment','waste','restock')),
 reason text not null check(char_length(trim(reason)) between 1 and 500),
 idempotency_key text not null,created_by uuid not null default auth.uid() references auth.users(id),created_at timestamptz not null default now(),
 unique(restaurant_id,idempotency_key),
 foreign key(restaurant_id,ingredient_id) references public.web_pos_ingredients(restaurant_id,id) on delete cascade
);
alter table public.web_pos_ingredients enable row level security;
alter table public.web_pos_recipe_components enable row level security;
alter table public.web_pos_stock_movements enable row level security;
revoke all on public.web_pos_ingredients,public.web_pos_recipe_components,public.web_pos_stock_movements from anon;
grant select,insert,update on public.web_pos_ingredients,public.web_pos_recipe_components to authenticated;
grant select,insert on public.web_pos_stock_movements to authenticated;
drop policy if exists web_pos_ingredients_read on public.web_pos_ingredients;
create policy web_pos_ingredients_read on public.web_pos_ingredients for select to authenticated using(public.is_restaurant_member(restaurant_id));
drop policy if exists web_pos_ingredients_write on public.web_pos_ingredients;
create policy web_pos_ingredients_write on public.web_pos_ingredients for all to authenticated using(public.has_restaurant_role(restaurant_id,array['owner','manager'])) with check(public.has_restaurant_role(restaurant_id,array['owner','manager']));
drop policy if exists web_pos_recipes_read on public.web_pos_recipe_components;
create policy web_pos_recipes_read on public.web_pos_recipe_components for select to authenticated using(public.is_restaurant_member(restaurant_id));
drop policy if exists web_pos_recipes_write on public.web_pos_recipe_components;
create policy web_pos_recipes_write on public.web_pos_recipe_components for all to authenticated using(public.has_restaurant_role(restaurant_id,array['owner','manager'])) with check(public.has_restaurant_role(restaurant_id,array['owner','manager']));
drop policy if exists web_pos_stock_read on public.web_pos_stock_movements;
create policy web_pos_stock_read on public.web_pos_stock_movements for select to authenticated using(public.is_restaurant_member(restaurant_id));
drop policy if exists web_pos_stock_write on public.web_pos_stock_movements;
create policy web_pos_stock_write on public.web_pos_stock_movements for insert to authenticated with check(public.has_restaurant_role(restaurant_id,array['owner','manager']) and created_by=auth.uid());
create or replace function public.web_pos_adjust_ingredient_stock(p_restaurant_id uuid,p_ingredient_id uuid,p_delta_milli bigint,p_reason text,p_idempotency_key text)
returns bigint language plpgsql security definer set search_path=public,pg_temp as $$
declare v_stock bigint;
begin
 if auth.uid() is null or not public.has_restaurant_role(p_restaurant_id,array['owner','manager']) then raise exception 'Not authorized to adjust Web POS stock'; end if;
 if p_delta_milli=0 or nullif(trim(p_reason),'') is null or nullif(trim(p_idempotency_key),'') is null then raise exception 'A non-zero quantity, reason and idempotency key are required'; end if;
 if exists(select 1 from public.web_pos_stock_movements where restaurant_id=p_restaurant_id and idempotency_key=p_idempotency_key) then
  select stock_quantity_milli into v_stock from public.web_pos_ingredients where id=p_ingredient_id and restaurant_id=p_restaurant_id; return v_stock;
 end if;
 update public.web_pos_ingredients set stock_quantity_milli=stock_quantity_milli+p_delta_milli,updated_at=now()
 where id=p_ingredient_id and restaurant_id=p_restaurant_id and is_active and stock_quantity_milli+p_delta_milli>=0 returning stock_quantity_milli into v_stock;
 if v_stock is null then raise exception 'Ingredient not found, inactive, or adjustment would make stock negative'; end if;
 insert into public.web_pos_stock_movements(restaurant_id,ingredient_id,quantity_delta_milli,movement_type,reason,idempotency_key,created_by)
 values(p_restaurant_id,p_ingredient_id,p_delta_milli,case when p_delta_milli<0 then 'waste' else 'adjustment' end,trim(p_reason),p_idempotency_key,auth.uid());
 return v_stock;
end; $$;
revoke all on function public.web_pos_adjust_ingredient_stock(uuid,uuid,bigint,text,text) from public,anon;
grant execute on function public.web_pos_adjust_ingredient_stock(uuid,uuid,bigint,text,text) to authenticated;

commit;