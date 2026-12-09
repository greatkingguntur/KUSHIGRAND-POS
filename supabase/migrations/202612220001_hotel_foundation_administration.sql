-- PR 1: Hotel foundation and administration (7 modules / 49 feature scope)
begin;

alter table public.restaurants
  add column if not exists business_type text not null default 'restaurant'
  check (business_type in ('restaurant','hotel','hotel_restaurant'));

create table if not exists public.hotel_properties (
  id uuid primary key default gen_random_uuid(),
  restaurant_id uuid not null unique references public.restaurants(id) on delete restrict,
  legal_name text,
  display_name text not null check (char_length(trim(display_name)) between 2 and 140),
  property_code text,
  description text,
  phone text,
  email text,
  website text,
  address_line1 text,
  address_line2 text,
  city text,
  state text,
  postal_code text,
  country text not null default 'India',
  timezone text not null default 'Asia/Kolkata',
  currency_code char(3) not null default 'INR',
  check_in_time time not null default '12:00',
  check_out_time time not null default '11:00',
  tax_registration_number text,
  invoice_prefix text not null default 'HTL',
  invoice_footer text,
  logo_path text,
  settings jsonb not null default '{}'::jsonb check(jsonb_typeof(settings)='object'),
  is_active boolean not null default true,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (restaurant_id, property_code)
);

create table if not exists public.hotel_buildings (
  id uuid primary key default gen_random_uuid(),
  hotel_id uuid not null references public.hotel_properties(id) on delete cascade,
  name text not null check(char_length(trim(name)) between 1 and 100),
  code text,
  description text,
  sort_order integer not null default 0,
  is_active boolean not null default true,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique(hotel_id,id),
  unique(hotel_id,name),
  unique(hotel_id,code)
);

create table if not exists public.hotel_floors (
  id uuid primary key default gen_random_uuid(),
  hotel_id uuid not null references public.hotel_properties(id) on delete cascade,
  building_id uuid not null,
  name text not null check(char_length(trim(name)) between 1 and 80),
  floor_number integer not null,
  sort_order integer not null default 0,
  is_active boolean not null default true,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique(hotel_id,id),
  unique(hotel_id,building_id,floor_number),
  foreign key(hotel_id,building_id) references public.hotel_buildings(hotel_id,id) on delete cascade
);

create table if not exists public.hotel_room_types (
  id uuid primary key default gen_random_uuid(),
  hotel_id uuid not null references public.hotel_properties(id) on delete cascade,
  name text not null check(char_length(trim(name)) between 1 and 80),
  code text not null,
  description text,
  max_adults integer not null default 2 check(max_adults between 1 and 20),
  max_children integer not null default 0 check(max_children between 0 and 20),
  bed_configuration text,
  base_occupancy integer not null default 2 check(base_occupancy between 1 and 20),
  size_sqft numeric(9,2) check(size_sqft is null or size_sqft > 0),
  is_active boolean not null default true,
  sort_order integer not null default 0,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique(hotel_id,id),
  unique(hotel_id,code),
  unique(hotel_id,name)
);

create table if not exists public.hotel_amenities (
  id uuid primary key default gen_random_uuid(),
  hotel_id uuid not null references public.hotel_properties(id) on delete cascade,
  name text not null check(char_length(trim(name)) between 1 and 80),
  category text not null default 'room',
  icon text,
  is_active boolean not null default true,
  created_at timestamptz not null default now(),
  unique(hotel_id,id),
  unique(hotel_id,name)
);

create table if not exists public.hotel_room_type_amenities (
  hotel_id uuid not null,
  room_type_id uuid not null,
  amenity_id uuid not null,
  primary key(hotel_id,room_type_id,amenity_id),
  foreign key(hotel_id,room_type_id) references public.hotel_room_types(hotel_id,id) on delete cascade,
  foreign key(hotel_id,amenity_id) references public.hotel_amenities(hotel_id,id) on delete cascade
);

create table if not exists public.hotel_rooms (
  id uuid primary key default gen_random_uuid(),
  hotel_id uuid not null references public.hotel_properties(id) on delete cascade,
  building_id uuid not null,
  floor_id uuid not null,
  room_type_id uuid not null,
  room_number text not null check(char_length(trim(room_number)) between 1 and 20),
  room_name text,
  operational_status text not null default 'available'
    check(operational_status in ('available','reserved','occupied','cleaning','maintenance','blocked')),
  housekeeping_status text not null default 'clean'
    check(housekeeping_status in ('clean','dirty','inspected','in_progress','out_of_order')),
  notes text,
  is_active boolean not null default true,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique(hotel_id,id),
  unique(hotel_id,room_number),
  foreign key(hotel_id,building_id) references public.hotel_buildings(hotel_id,id) on delete restrict,
  foreign key(hotel_id,floor_id) references public.hotel_floors(hotel_id,id) on delete restrict,
  foreign key(hotel_id,room_type_id) references public.hotel_room_types(hotel_id,id) on delete restrict
);

create table if not exists public.hotel_tariffs (
  id uuid primary key default gen_random_uuid(),
  hotel_id uuid not null references public.hotel_properties(id) on delete cascade,
  room_type_id uuid not null,
  name text not null check(char_length(trim(name)) between 1 and 100),
  code text not null,
  rate_plan text not null default 'standard' check(rate_plan in ('standard','non_refundable','corporate','seasonal','custom')),
  base_rate numeric(12,2) not null check(base_rate >= 0),
  extra_adult_rate numeric(12,2) not null default 0 check(extra_adult_rate >= 0),
  extra_child_rate numeric(12,2) not null default 0 check(extra_child_rate >= 0),
  tax_inclusive boolean not null default false,
  valid_from date,
  valid_to date,
  days_of_week smallint[] not null default array[0,1,2,3,4,5,6],
  is_active boolean not null default true,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique(hotel_id,id),
  unique(hotel_id,code),
  foreign key(hotel_id,room_type_id) references public.hotel_room_types(hotel_id,id) on delete restrict,
  check(valid_to is null or valid_from is null or valid_to >= valid_from),
  check(array_position(days_of_week,7) is null and days_of_week <@ array[0,1,2,3,4,5,6]::smallint[])
);

create table if not exists public.hotel_staff_profiles (
  id uuid primary key default gen_random_uuid(),
  hotel_id uuid not null references public.hotel_properties(id) on delete cascade,
  user_id uuid references auth.users(id) on delete set null,
  full_name text not null check(char_length(trim(full_name)) between 1 and 120),
  email text,
  phone text,
  job_title text,
  department text,
  employment_status text not null default 'active' check(employment_status in ('active','invited','inactive')),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique(hotel_id,id),
  unique(hotel_id,user_id)
);

create table if not exists public.hotel_roles (
  id uuid primary key default gen_random_uuid(),
  hotel_id uuid not null references public.hotel_properties(id) on delete cascade,
  name text not null check(char_length(trim(name)) between 2 and 60),
  description text,
  is_system boolean not null default false,
  created_at timestamptz not null default now(),
  unique(hotel_id,id),
  unique(hotel_id,name)
);

create table if not exists public.hotel_permissions (
  id uuid primary key default gen_random_uuid(),
  permission_key text not null unique,
  module text not null,
  description text not null
);

create table if not exists public.hotel_role_permissions (
  hotel_id uuid not null,
  role_id uuid not null,
  permission_id uuid not null references public.hotel_permissions(id) on delete cascade,
  primary key(hotel_id,role_id,permission_id),
  foreign key(hotel_id,role_id) references public.hotel_roles(hotel_id,id) on delete cascade
);

create table if not exists public.hotel_staff_role_assignments (
  hotel_id uuid not null,
  staff_id uuid not null,
  role_id uuid not null,
  assigned_by uuid references auth.users(id) on delete set null,
  created_at timestamptz not null default now(),
  primary key(hotel_id,staff_id,role_id),
  foreign key(hotel_id,staff_id) references public.hotel_staff_profiles(hotel_id,id) on delete cascade,
  foreign key(hotel_id,role_id) references public.hotel_roles(hotel_id,id) on delete cascade
);

create table if not exists public.hotel_audit_events (
  id bigint generated always as identity primary key,
  hotel_id uuid not null references public.hotel_properties(id) on delete cascade,
  actor_user_id uuid references auth.users(id) on delete set null,
  action text not null,
  entity_type text not null,
  entity_id text,
  details jsonb not null default '{}'::jsonb check(jsonb_typeof(details)='object'),
  created_at timestamptz not null default now()
);

create index if not exists hotel_buildings_order_idx on public.hotel_buildings(hotel_id,is_active,sort_order);
create index if not exists hotel_floors_order_idx on public.hotel_floors(hotel_id,building_id,sort_order);
create index if not exists hotel_rooms_floor_status_idx on public.hotel_rooms(hotel_id,floor_id,operational_status) where is_active;
create index if not exists hotel_tariffs_room_type_idx on public.hotel_tariffs(hotel_id,room_type_id,is_active);
create index if not exists hotel_staff_user_idx on public.hotel_staff_profiles(hotel_id,user_id);
create index if not exists hotel_audit_recent_idx on public.hotel_audit_events(hotel_id,created_at desc);

insert into public.hotel_permissions(permission_key,module,description) values
 ('hotel.dashboard.view','dashboard','View hotel dashboard'),
 ('hotel.profile.manage','settings','Manage hotel profile and settings'),
 ('hotel.buildings.manage','rooms','Manage buildings and floors'),
 ('hotel.room_types.manage','rooms','Manage room types and amenities'),
 ('hotel.rooms.manage','rooms','Manage room inventory and statuses'),
 ('hotel.tariffs.manage','pricing','Manage room tariffs and pricing'),
 ('hotel.staff.manage','staff','Manage hotel staff'),
 ('hotel.roles.manage','staff','Manage hotel roles and permissions')
on conflict(permission_key) do nothing;

-- Membership is anchored to the existing Funtastik business membership.
create or replace function public.is_hotel_member(p_hotel_id uuid)
returns boolean language sql stable security definer set search_path=''
as $$
 select exists(
  select 1 from public.hotel_properties hp
  join public.restaurant_memberships rm on rm.restaurant_id=hp.restaurant_id
  where hp.id=p_hotel_id and rm.user_id=(select auth.uid()) and rm.status='active'
 );
$$;

create or replace function public.has_hotel_admin_access(p_hotel_id uuid)
returns boolean language sql stable security definer set search_path=''
as $$
 select exists(
  select 1 from public.hotel_properties hp
  join public.restaurant_memberships rm on rm.restaurant_id=hp.restaurant_id
  where hp.id=p_hotel_id and rm.user_id=(select auth.uid()) and rm.status='active'
   and rm.role in ('owner','manager')
 );
$$;

create or replace function public.can_manage_hotel_business(p_restaurant_id uuid)
returns boolean language sql stable security definer set search_path=''
as $$
 select exists(
  select 1 from public.restaurant_memberships rm
  where rm.restaurant_id=p_restaurant_id and rm.user_id=(select auth.uid())
   and rm.status='active' and rm.role in ('owner','manager')
 );
$$;

revoke all on function public.is_hotel_member(uuid) from public,anon;
revoke all on function public.has_hotel_admin_access(uuid) from public,anon;
revoke all on function public.can_manage_hotel_business(uuid) from public,anon;
grant execute on function public.is_hotel_member(uuid),public.has_hotel_admin_access(uuid),public.can_manage_hotel_business(uuid) to authenticated;

do $$
declare t text;
begin
 foreach t in array array[
  'hotel_properties','hotel_buildings','hotel_floors','hotel_room_types','hotel_amenities',
  'hotel_room_type_amenities','hotel_rooms','hotel_tariffs','hotel_staff_profiles',
  'hotel_roles','hotel_role_permissions','hotel_staff_role_assignments','hotel_audit_events'
 ] loop
  execute format('alter table public.%I enable row level security',t);
  execute format('revoke all on public.%I from anon',t);
  execute format('grant select,insert,update,delete on public.%I to authenticated',t);
 end loop;
end $$;

drop policy if exists hotel_properties_member_access on public.hotel_properties;
drop policy if exists hotel_properties_admin_manage on public.hotel_properties;
drop policy if exists hotel_properties_owner_insert on public.hotel_properties;
drop policy if exists hotel_properties_admin_update on public.hotel_properties;
create policy hotel_properties_member_access on public.hotel_properties for select to authenticated using(public.is_hotel_member(id));
create policy hotel_properties_owner_insert on public.hotel_properties for insert to authenticated with check(public.can_manage_hotel_business(restaurant_id));
create policy hotel_properties_admin_update on public.hotel_properties for update to authenticated using(public.has_hotel_admin_access(id)) with check(public.has_hotel_admin_access(id));

do $$
declare t text;
begin
 foreach t in array array[
  'hotel_buildings','hotel_floors','hotel_room_types','hotel_amenities','hotel_room_type_amenities',
  'hotel_rooms','hotel_tariffs','hotel_staff_profiles','hotel_roles','hotel_role_permissions',
  'hotel_staff_role_assignments'
 ] loop
  execute format('drop policy if exists %I on public.%I',t||'_member_read',t);
  execute format('create policy %I on public.%I for select to authenticated using(public.is_hotel_member(hotel_id))',t||'_member_read',t);
  execute format('drop policy if exists %I on public.%I',t||'_admin_manage',t);
  execute format('create policy %I on public.%I for all to authenticated using(public.has_hotel_admin_access(hotel_id)) with check(public.has_hotel_admin_access(hotel_id))',t||'_admin_manage',t);
 end loop;
end $$;

drop policy if exists hotel_audit_member_read on public.hotel_audit_events;
create policy hotel_audit_member_read on public.hotel_audit_events for select to authenticated using(public.has_hotel_admin_access(hotel_id));
drop policy if exists hotel_audit_admin_insert on public.hotel_audit_events;
create policy hotel_audit_admin_insert on public.hotel_audit_events for insert to authenticated with check(public.has_hotel_admin_access(hotel_id) and actor_user_id=(select auth.uid()));

commit;
