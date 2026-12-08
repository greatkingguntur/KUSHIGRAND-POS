-- Separately paid Hospitality entitlement. Existing free POS access is untouched.
begin;

create table if not exists public.hospitality_access_requests (
  id uuid primary key default gen_random_uuid(),
  restaurant_id uuid not null references public.restaurants(id) on delete restrict,
  requested_by uuid not null references auth.users(id) on delete restrict,
  status text not null default 'pending' check (status in ('pending','approved','rejected','cancelled')),
  customer_note text,
  created_at timestamptz not null default now(),
  reviewed_at timestamptz,
  reviewed_by uuid references auth.users(id) on delete set null,
  review_note text
);
create index if not exists hospitality_access_requests_restaurant_created_idx
  on public.hospitality_access_requests(restaurant_id, created_at desc);
create unique index if not exists hospitality_access_one_pending_request_idx
  on public.hospitality_access_requests(restaurant_id) where status='pending';

create table if not exists public.hospitality_entitlements (
  id uuid primary key default gen_random_uuid(),
  restaurant_id uuid not null unique references public.restaurants(id) on delete restrict,
  status text not null default 'inactive' check (status in ('inactive','active','suspended','revoked','expired')),
  starts_at timestamptz,
  expires_at timestamptz,
  payment_reference text,
  payment_method text check (payment_method is null or payment_method in ('cash','upi','bank_transfer','card_terminal','other')),
  amount_paise bigint check (amount_paise is null or amount_paise > 0),
  verified_by uuid references auth.users(id) on delete set null,
  verified_at timestamptz,
  source_request_id uuid references public.hospitality_access_requests(id) on delete restrict,
  admin_note text,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  check (expires_at is null or starts_at is null or expires_at > starts_at),
  check (status <> 'active' or (starts_at is not null and payment_reference is not null and amount_paise is not null and verified_by is not null and verified_at is not null))
);
create index if not exists hospitality_entitlements_status_expiry_idx
  on public.hospitality_entitlements(status, expires_at);

create table if not exists public.hospitality_entitlement_events (
  id uuid primary key default gen_random_uuid(),
  restaurant_id uuid not null references public.restaurants(id) on delete restrict,
  entitlement_id uuid references public.hospitality_entitlements(id) on delete restrict,
  request_id uuid references public.hospitality_access_requests(id) on delete restrict,
  actor_user_id uuid references auth.users(id) on delete set null,
  action text not null check (action in ('requested','approved','rejected','activated','renewed','suspended','revoked','expired')),
  details jsonb not null default '{}'::jsonb check (jsonb_typeof(details)='object'),
  created_at timestamptz not null default now()
);
create index if not exists hospitality_entitlement_events_restaurant_idx
  on public.hospitality_entitlement_events(restaurant_id, created_at desc);

alter table public.hospitality_access_requests enable row level security;
alter table public.hospitality_entitlements enable row level security;
alter table public.hospitality_entitlement_events enable row level security;
revoke all on public.hospitality_access_requests, public.hospitality_entitlements, public.hospitality_entitlement_events from anon, authenticated;
grant select, insert, update, delete on public.hospitality_access_requests, public.hospitality_entitlements, public.hospitality_entitlement_events to service_role;

create or replace function public.restaurant_has_hospitality_entitlement(p_restaurant_id uuid)
returns boolean
language sql stable security definer set search_path=''
as $$
  select exists (
    select 1
    from public.restaurant_memberships m
    join public.hospitality_entitlements h on h.restaurant_id=m.restaurant_id
    where m.restaurant_id=p_restaurant_id
      and m.user_id=(select auth.uid())
      and m.status='active'
      and h.status='active'
      and h.starts_at <= now()
      and (h.expires_at is null or h.expires_at > now())
  );
$$;
revoke all on function public.restaurant_has_hospitality_entitlement(uuid) from public, anon;
grant execute on function public.restaurant_has_hospitality_entitlement(uuid) to authenticated, service_role;

commit;
