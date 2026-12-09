begin;

create table if not exists public.hospitality_guests (
  id uuid primary key default gen_random_uuid(),
  restaurant_id uuid not null references public.restaurants(id) on delete restrict,
  full_name text not null check (length(trim(full_name)) between 1 and 160),
  mobile_number text,
  email text,
  address text,
  notes text,
  is_active boolean not null default true,
  created_by uuid references auth.users(id) on delete set null,
  updated_by uuid references auth.users(id) on delete set null,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (restaurant_id,id),
  check (mobile_number is null or length(trim(mobile_number)) between 5 and 25),
  check (email is null or length(trim(email)) between 3 and 254)
);

create index if not exists hospitality_guests_tenant_name_idx
  on public.hospitality_guests(restaurant_id,lower(full_name)) where is_active;
create index if not exists hospitality_guests_tenant_mobile_idx
  on public.hospitality_guests(restaurant_id,mobile_number) where is_active and mobile_number is not null;
create index if not exists hospitality_guests_tenant_email_idx
  on public.hospitality_guests(restaurant_id,lower(email)) where is_active and email is not null;

-- Store only private object keys and minimal document metadata, never public URLs
-- or raw identity-document contents in relational rows.
create table if not exists public.hospitality_guest_identity_documents (
  id uuid primary key default gen_random_uuid(),
  restaurant_id uuid not null,
  guest_id uuid not null,
  document_type text not null check (document_type in ('passport','national_id','drivers_license','other')),
  storage_path text not null check (length(trim(storage_path)) between 1 and 500),
  document_last_four text check (document_last_four is null or document_last_four ~ '^[A-Za-z0-9]{4}$'),
  created_by uuid references auth.users(id) on delete set null,
  created_at timestamptz not null default now(),
  constraint hospitality_guest_documents_guest_same_tenant_fk
    foreign key (restaurant_id,guest_id)
    references public.hospitality_guests(restaurant_id,id)
    on delete restrict,
  unique (restaurant_id,id)
);

create index if not exists hospitality_guest_documents_tenant_guest_idx
  on public.hospitality_guest_identity_documents(restaurant_id,guest_id);

alter table public.hospitality_guests enable row level security;
alter table public.hospitality_guest_identity_documents enable row level security;
revoke all on public.hospitality_guests,public.hospitality_guest_identity_documents from anon,authenticated;
grant select,insert,update,delete on public.hospitality_guests,public.hospitality_guest_identity_documents to service_role;

comment on table public.hospitality_guests is
  'Tenant-scoped Hospitality guest profiles. Access only through authorized server-side Hospitality APIs.';
comment on table public.hospitality_guest_identity_documents is
  'Restricted identity document metadata and private storage keys; never expose public document URLs. Access only through authorized server-side APIs.';

commit;
