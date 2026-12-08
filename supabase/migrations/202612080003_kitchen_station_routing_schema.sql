-- Kitchen station routing schema. Safe additive migration: no tables, rows,
-- columns, or existing policies are dropped.
begin;

create table if not exists public.kitchen_stations (
  id uuid primary key default gen_random_uuid(),
  restaurant_id uuid not null references public.restaurants(id) on delete restrict,
  name text not null check (char_length(trim(name)) between 1 and 80),
  is_active boolean not null default true,
  sort_order integer not null default 0,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (restaurant_id,id),
  unique (restaurant_id,name)
);

create table if not exists public.menu_item_kitchen_stations (
  restaurant_id uuid not null references public.restaurants(id) on delete restrict,
  menu_item_id uuid not null,
  station_id uuid not null,
  updated_at timestamptz not null default now(),
  primary key (restaurant_id,menu_item_id),
  foreign key (restaurant_id,menu_item_id)
    references public.menu_items(restaurant_id,id) on delete cascade,
  foreign key (restaurant_id,station_id)
    references public.kitchen_stations(restaurant_id,id) on delete restrict
);

create index if not exists kitchen_stations_active_idx
  on public.kitchen_stations(restaurant_id,is_active,sort_order);
create index if not exists menu_item_kitchen_station_idx
  on public.menu_item_kitchen_stations(restaurant_id,station_id);

alter table public.kitchen_stations enable row level security;
alter table public.menu_item_kitchen_stations enable row level security;
revoke all on public.kitchen_stations, public.menu_item_kitchen_stations from anon;
grant select,insert,update,delete
  on public.kitchen_stations, public.menu_item_kitchen_stations to authenticated;

do $$
begin
  if not exists (select 1 from pg_policies where schemaname='public' and tablename='kitchen_stations' and policyname='kitchen stations read members') then
    create policy "kitchen stations read members" on public.kitchen_stations
      for select to authenticated using (public.is_restaurant_member(restaurant_id));
  end if;
  if not exists (select 1 from pg_policies where schemaname='public' and tablename='kitchen_stations' and policyname='kitchen stations manage admins') then
    create policy "kitchen stations manage admins" on public.kitchen_stations
      for all to authenticated
      using (public.has_restaurant_role(restaurant_id,array['owner','manager']))
      with check (public.has_restaurant_role(restaurant_id,array['owner','manager']));
  end if;
  if not exists (select 1 from pg_policies where schemaname='public' and tablename='menu_item_kitchen_stations' and policyname='menu kitchen routes read members') then
    create policy "menu kitchen routes read members" on public.menu_item_kitchen_stations
      for select to authenticated using (public.is_restaurant_member(restaurant_id));
  end if;
  if not exists (select 1 from pg_policies where schemaname='public' and tablename='menu_item_kitchen_stations' and policyname='menu kitchen routes manage admins') then
    create policy "menu kitchen routes manage admins" on public.menu_item_kitchen_stations
      for all to authenticated
      using (public.has_restaurant_role(restaurant_id,array['owner','manager']))
      with check (public.has_restaurant_role(restaurant_id,array['owner','manager']));
  end if;
end $$;

commit;
notify pgrst, 'reload schema';
