-- Shared, tenant-isolated restaurant floor architect elements.
begin;
create table if not exists public.restaurant_floor_design_elements (
 id uuid primary key default gen_random_uuid(),
 restaurant_id uuid not null references public.restaurants(id) on delete cascade,
 section text not null default 'Main',
 element_type text not null check (element_type in ('wall','chair','sofa','counter','reception','service_station','zone')),
 label text not null default '',
 position_x integer not null default 24 check (position_x between 0 and 10000),
 position_y integer not null default 24 check (position_y between 0 and 10000),
 width integer not null default 100 check (width between 20 and 2000),
 height integer not null default 40 check (height between 12 and 2000),
 rotation integer not null default 0 check (rotation between 0 and 359),
 style jsonb not null default '{}'::jsonb,
 created_by uuid not null default auth.uid(),
 created_at timestamptz not null default now(),
 updated_at timestamptz not null default now()
);
create index if not exists restaurant_floor_design_elements_lookup
 on public.restaurant_floor_design_elements(restaurant_id,section);
alter table public.restaurant_floor_design_elements enable row level security;
drop policy if exists restaurant_floor_design_elements_read on public.restaurant_floor_design_elements;
drop policy if exists restaurant_floor_design_elements_insert on public.restaurant_floor_design_elements;
drop policy if exists restaurant_floor_design_elements_update on public.restaurant_floor_design_elements;
drop policy if exists restaurant_floor_design_elements_delete on public.restaurant_floor_design_elements;
create policy restaurant_floor_design_elements_read on public.restaurant_floor_design_elements
 for select to authenticated using (public.has_restaurant_role(restaurant_id,array['owner','manager','server','waiter']));
create policy restaurant_floor_design_elements_insert on public.restaurant_floor_design_elements
 for insert to authenticated with check (public.has_restaurant_role(restaurant_id,array['owner','manager']) and created_by=(select auth.uid()));
create policy restaurant_floor_design_elements_update on public.restaurant_floor_design_elements
 for update to authenticated using (public.has_restaurant_role(restaurant_id,array['owner','manager']))
 with check (public.has_restaurant_role(restaurant_id,array['owner','manager']));
create policy restaurant_floor_design_elements_delete on public.restaurant_floor_design_elements
 for delete to authenticated using (public.has_restaurant_role(restaurant_id,array['owner','manager']));
grant select,insert,update,delete on public.restaurant_floor_design_elements to authenticated;
commit;
