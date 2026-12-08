begin;

create table if not exists public.hospitality_room_types (
  id uuid primary key default gen_random_uuid(),
  restaurant_id uuid not null references public.restaurants(id) on delete restrict,
  name text not null check (length(trim(name)) between 1 and 80),
  description text,
  default_capacity integer not null default 2 check (default_capacity between 1 and 50),
  amenities jsonb not null default '[]'::jsonb check (jsonb_typeof(amenities)='array'),
  is_active boolean not null default true,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (restaurant_id,id)
);
create unique index if not exists hospitality_room_types_tenant_name_idx
  on public.hospitality_room_types(restaurant_id,lower(name));

create table if not exists public.hospitality_rooms (
  id uuid primary key default gen_random_uuid(),
  restaurant_id uuid not null references public.restaurants(id) on delete restrict,
  room_type_id uuid,
  room_number text not null check (length(trim(room_number)) between 1 and 20),
  floor_number integer not null default 0 check (floor_number between -5 and 250),
  room_name text,
  capacity integer not null default 2 check (capacity between 1 and 50),
  amenities jsonb not null default '[]'::jsonb check (jsonb_typeof(amenities)='array'),
  tariff_paise bigint not null default 0 check (tariff_paise >= 0),
  tariff_basis text not null default 'per_night' check (tariff_basis in ('per_night','per_day','per_hour')),
  status text not null default 'available' check (status in ('available','reserved','occupied','cleaning','maintenance','checkout_pending')),
  notes text,
  is_active boolean not null default true,
  created_by uuid references auth.users(id) on delete set null,
  updated_by uuid references auth.users(id) on delete set null,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (restaurant_id,id),
  unique (restaurant_id,room_number),
  constraint hospitality_rooms_type_same_tenant_fk
    foreign key (restaurant_id,room_type_id)
    references public.hospitality_room_types(restaurant_id,id)
    on delete restrict
);

create index if not exists hospitality_rooms_tenant_floor_idx
  on public.hospitality_rooms(restaurant_id,floor_number,room_number);
create index if not exists hospitality_rooms_tenant_status_idx
  on public.hospitality_rooms(restaurant_id,status) where is_active;
create index if not exists hospitality_rooms_tenant_type_idx
  on public.hospitality_rooms(restaurant_id,room_type_id) where is_active;

alter table public.hospitality_room_types enable row level security;
alter table public.hospitality_rooms enable row level security;
revoke all on public.hospitality_room_types,public.hospitality_rooms from anon,authenticated;
grant select,insert,update,delete on public.hospitality_room_types,public.hospitality_rooms to service_role;

-- Browser clients cannot bypass the trusted Hospitality API. Service-role
-- Edge Functions must validate membership, role and active entitlement before
-- any write; this also keeps the first schema rollout closed by default.
comment on table public.hospitality_room_types is
  'Tenant-scoped Hospitality room types. Access only through authorized server-side Hospitality APIs.';
comment on table public.hospitality_rooms is
  'Tenant-scoped Hospitality rooms. Access only through authorized server-side Hospitality APIs.';

commit;
