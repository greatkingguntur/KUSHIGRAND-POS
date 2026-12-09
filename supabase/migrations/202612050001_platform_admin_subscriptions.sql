-- Funtastik platform administration and subscription foundation.
-- Super Admin membership is provisioned only by trusted operators/service role.
begin;

create table if not exists public.platform_admins (
  user_id uuid primary key references auth.users(id) on delete restrict,
  status text not null default 'active' check (status in ('active','suspended')),
  display_name text,
  created_at timestamptz not null default now(),
  created_by uuid references auth.users(id) on delete set null
);

alter table public.platform_admins enable row level security;
revoke all on public.platform_admins from anon, authenticated;
grant select, insert, update, delete on public.platform_admins to service_role;

create or replace function public.is_platform_admin()
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select exists (
    select 1 from public.platform_admins a
    where a.user_id = (select auth.uid()) and a.status = 'active'
  );
$$;
revoke all on function public.is_platform_admin() from public, anon;
grant execute on function public.is_platform_admin() to authenticated, service_role;

create table if not exists public.subscription_plans (
  id uuid primary key default gen_random_uuid(),
  code text not null unique check (code ~ '^[a-z0-9_]{2,40}$'),
  name text not null check (char_length(trim(name)) between 2 and 80),
  description text not null default '',
  monthly_price_paise integer not null check (monthly_price_paise >= 0),
  annual_price_paise integer not null check (annual_price_paise >= 0),
  trial_days integer not null default 7 check (trial_days between 0 and 90),
  max_devices integer not null check (max_devices between 1 and 1000),
  max_staff integer not null check (max_staff between 1 and 10000),
  features jsonb not null default '{}'::jsonb check (jsonb_typeof(features) = 'object'),
  is_active boolean not null default true,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
alter table public.subscription_plans enable row level security;
revoke all on public.subscription_plans from anon, authenticated;
grant select, insert, update, delete on public.subscription_plans to service_role;

create table if not exists public.restaurant_subscriptions (
  id uuid primary key default gen_random_uuid(),
  restaurant_id uuid not null references public.restaurants(id) on delete restrict,
  plan_id uuid references public.subscription_plans(id) on delete restrict,
  status text not null default 'trialing'
    check (status in ('trialing','active','past_due','suspended','cancelled','expired')),
  trial_started_at timestamptz,
  trial_ends_at timestamptz,
  current_period_starts_at timestamptz,
  current_period_ends_at timestamptz,
  grace_ends_at timestamptz,
  cancelled_at timestamptz,
  override_reason text,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (restaurant_id),
  check (trial_ends_at is null or trial_started_at is null or trial_ends_at >= trial_started_at),
  check (current_period_ends_at is null or current_period_starts_at is null or current_period_ends_at >= current_period_starts_at)
);
create index if not exists restaurant_subscriptions_status_idx
  on public.restaurant_subscriptions(status, current_period_ends_at);
alter table public.restaurant_subscriptions enable row level security;
revoke all on public.restaurant_subscriptions from anon, authenticated;
grant select, insert, update, delete on public.restaurant_subscriptions to service_role;

create table if not exists public.platform_audit_events (
  id uuid primary key default gen_random_uuid(),
  actor_user_id uuid references auth.users(id) on delete set null,
  action text not null check (char_length(trim(action)) between 1 and 120),
  target_type text not null check (char_length(trim(target_type)) between 1 and 80),
  target_id text,
  details jsonb not null default '{}'::jsonb check (jsonb_typeof(details) = 'object'),
  created_at timestamptz not null default now()
);
create index if not exists platform_audit_events_created_idx
  on public.platform_audit_events(created_at desc);
alter table public.platform_audit_events enable row level security;
revoke all on public.platform_audit_events from anon, authenticated;
grant select, insert on public.platform_audit_events to service_role;

-- Safe trial bootstrap is a trusted-backend operation only. It is idempotent
-- and cannot be invoked by a restaurant owner or a client application.
create or replace function public.start_restaurant_trial(
  p_restaurant_id uuid,
  p_plan_id uuid,
  p_trial_days integer default 7
)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_subscription_id uuid;
  v_days integer := coalesce(p_trial_days, 7);
begin
  if auth.role() <> 'service_role' then
    raise exception 'Trusted service required' using errcode = '42501';
  end if;
  if v_days < 0 or v_days > 90 then
    raise exception 'Invalid trial duration' using errcode = '22023';
  end if;
  if not exists (select 1 from public.restaurants r where r.id = p_restaurant_id) then
    raise exception 'Restaurant not found' using errcode = 'P0002';
  end if;
  if not exists (select 1 from public.subscription_plans p where p.id = p_plan_id and p.is_active) then
    raise exception 'Active subscription plan required' using errcode = '22023';
  end if;

  insert into public.restaurant_subscriptions(
    restaurant_id, plan_id, status, trial_started_at, trial_ends_at
  ) values (
    p_restaurant_id, p_plan_id, 'trialing', now(), now() + make_interval(days => v_days)
  )
  on conflict (restaurant_id) do nothing
  returning id into v_subscription_id;

  if v_subscription_id is null then
    select id into v_subscription_id from public.restaurant_subscriptions
     where restaurant_id = p_restaurant_id;
  end if;
  return v_subscription_id;
end;
$$;
revoke all on function public.start_restaurant_trial(uuid,uuid,integer) from public, anon, authenticated;
grant execute on function public.start_restaurant_trial(uuid,uuid,integer) to service_role;

commit;
