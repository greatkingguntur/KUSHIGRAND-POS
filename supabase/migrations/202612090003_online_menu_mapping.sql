-- Tenant-scoped mapping between Funtastik menu items and marketplace catalogues.
begin;
create table if not exists public.online_menu_mappings (
  id uuid primary key default gen_random_uuid(),
  restaurant_id uuid not null references public.restaurants(id) on delete restrict,
  connection_id uuid not null,
  channel text not null check (channel in ('swiggy','zomato')),
  external_item_id text not null,
  external_variant_id text not null default '',
  menu_item_id uuid not null,
  mapping_status text not null default 'active'
    check (mapping_status in ('active','needs_review','disabled')),
  last_verified_at timestamptz,
  last_error_code text,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (restaurant_id, channel, external_item_id, external_variant_id),
  foreign key (restaurant_id, connection_id)
    references public.online_channel_connections(restaurant_id, id) on delete cascade,
  foreign key (restaurant_id, menu_item_id)
    references public.menu_items(restaurant_id, id) on delete restrict
);
create index if not exists online_menu_mappings_local_item_idx
  on public.online_menu_mappings(restaurant_id, menu_item_id);
create index if not exists online_menu_mappings_connection_idx
  on public.online_menu_mappings(restaurant_id, connection_id, mapping_status);
alter table public.online_menu_mappings enable row level security;
revoke all on public.online_menu_mappings from anon;
grant select, insert, update, delete on public.online_menu_mappings to authenticated;
drop policy if exists "online menu mappings read members" on public.online_menu_mappings;
create policy "online menu mappings read members" on public.online_menu_mappings
  for select to authenticated using (public.is_restaurant_member(restaurant_id));
drop policy if exists "online menu mappings manage admins" on public.online_menu_mappings;
create policy "online menu mappings manage admins" on public.online_menu_mappings
  for all to authenticated
  using (public.has_restaurant_role(restaurant_id, array['owner','manager']))
  with check (public.has_restaurant_role(restaurant_id, array['owner','manager']));
commit;
notify pgrst, 'reload schema';
