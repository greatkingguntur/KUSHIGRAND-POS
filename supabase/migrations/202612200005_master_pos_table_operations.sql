-- Master POS floor layout, table operational states and reservations.
begin;
alter table public.dining_tables
 add column if not exists shape text not null default 'rectangle' check(shape in ('rectangle','round','square')),
 add column if not exists position_x numeric(8,2) not null default 0,
 add column if not exists position_y numeric(8,2) not null default 0,
 add column if not exists operational_status text not null default 'ready' check(operational_status in ('ready','cleaning','blocked')),
 add column if not exists assigned_server_id uuid references auth.users(id) on delete set null,
 add column if not exists merge_group_id uuid;
create table if not exists public.dining_table_sections(
 id uuid primary key default gen_random_uuid(),
 restaurant_id uuid not null references public.restaurants(id) on delete restrict,
 name text not null check(char_length(trim(name)) between 1 and 60),
 sort_order integer not null default 0,
 is_active boolean not null default true,
 created_at timestamptz not null default now(),
 updated_at timestamptz not null default now(),
 unique(restaurant_id,id),unique(restaurant_id,name)
);
create table if not exists public.dining_table_groups(
 id uuid primary key default gen_random_uuid(),
 restaurant_id uuid not null references public.restaurants(id) on delete restrict,
 primary_table_id uuid not null,
 name text,
 created_by uuid not null default auth.uid() references auth.users(id),
 created_at timestamptz not null default now(),
 updated_at timestamptz not null default now(),
 unique(restaurant_id,id),
 foreign key(restaurant_id,primary_table_id) references public.dining_tables(restaurant_id,id) on delete cascade
);
create table if not exists public.dining_table_reservations(
 id uuid primary key default gen_random_uuid(),
 restaurant_id uuid not null references public.restaurants(id) on delete restrict,
 guest_name text not null check(char_length(trim(guest_name)) between 1 and 120),
 guest_phone text,
 party_size integer not null check(party_size between 1 and 50),
 reservation_at timestamptz not null,
 duration_minutes integer not null default 90 check(duration_minutes between 15 and 720),
 status text not null default 'booked' check(status in ('booked','seated','completed','cancelled','no_show')),
 notes text,
 idempotency_key text not null check(char_length(idempotency_key) between 8 and 160),
 created_by uuid not null default auth.uid() references auth.users(id),
 created_at timestamptz not null default now(),
 updated_at timestamptz not null default now(),
 unique(restaurant_id,id),unique(restaurant_id,idempotency_key)
);
create table if not exists public.dining_table_reservation_assignments(
 restaurant_id uuid not null references public.restaurants(id) on delete restrict,
 reservation_id uuid not null,table_id uuid not null,
 created_at timestamptz not null default now(),
 primary key(restaurant_id,reservation_id,table_id),
 foreign key(restaurant_id,reservation_id) references public.dining_table_reservations(restaurant_id,id) on delete cascade,
 foreign key(restaurant_id,table_id) references public.dining_tables(restaurant_id,id) on delete restrict
);
create index if not exists dining_table_sections_order_idx on public.dining_table_sections(restaurant_id,is_active,sort_order);
create index if not exists dining_table_reservations_time_idx on public.dining_table_reservations(restaurant_id,status,reservation_at);
create index if not exists dining_table_reservation_table_idx on public.dining_table_reservation_assignments(restaurant_id,table_id);
alter table public.dining_table_sections enable row level security;
alter table public.dining_table_groups enable row level security;
alter table public.dining_table_reservations enable row level security;
alter table public.dining_table_reservation_assignments enable row level security;
revoke all on public.dining_table_sections,public.dining_table_groups,public.dining_table_reservations,public.dining_table_reservation_assignments from anon;
grant select,insert,update,delete on public.dining_table_sections,public.dining_table_groups,public.dining_table_reservations,public.dining_table_reservation_assignments to authenticated;
drop policy if exists "table sections read members" on public.dining_table_sections;
create policy "table sections read members" on public.dining_table_sections for select to authenticated using(public.is_restaurant_member(restaurant_id));
drop policy if exists "table sections manage admins" on public.dining_table_sections;
create policy "table sections manage admins" on public.dining_table_sections for all to authenticated using(public.has_restaurant_role(restaurant_id,array['owner','manager'])) with check(public.has_restaurant_role(restaurant_id,array['owner','manager']));
drop policy if exists "table groups read members" on public.dining_table_groups;
create policy "table groups read members" on public.dining_table_groups for select to authenticated using(public.is_restaurant_member(restaurant_id));
drop policy if exists "table groups manage admins" on public.dining_table_groups;
create policy "table groups manage admins" on public.dining_table_groups for all to authenticated using(public.has_restaurant_role(restaurant_id,array['owner','manager'])) with check(public.has_restaurant_role(restaurant_id,array['owner','manager']));
drop policy if exists "reservations read members" on public.dining_table_reservations;
create policy "reservations read members" on public.dining_table_reservations for select to authenticated using(public.is_restaurant_member(restaurant_id));
drop policy if exists "reservations manage service" on public.dining_table_reservations;
create policy "reservations manage service" on public.dining_table_reservations for all to authenticated using(public.has_restaurant_role(restaurant_id,array['owner','manager','server','cashier'])) with check(public.has_restaurant_role(restaurant_id,array['owner','manager','server','cashier']));
drop policy if exists "reservation assignments read members" on public.dining_table_reservation_assignments;
create policy "reservation assignments read members" on public.dining_table_reservation_assignments for select to authenticated using(public.is_restaurant_member(restaurant_id));
drop policy if exists "reservation assignments manage service" on public.dining_table_reservation_assignments;
create policy "reservation assignments manage service" on public.dining_table_reservation_assignments for all to authenticated using(public.has_restaurant_role(restaurant_id,array['owner','manager','server','cashier'])) with check(public.has_restaurant_role(restaurant_id,array['owner','manager','server','cashier']));
commit;
