-- Funtastik POS cloud foundation
-- PostgreSQL/Supabase migration. No existing SQLite data is modified.
-- All restaurant-owned data is tenant-scoped and protected by RLS.

begin;

create extension if not exists pgcrypto with schema extensions;

create table if not exists public.restaurants (
  id uuid primary key default gen_random_uuid(),
  name text not null check (char_length(trim(name)) between 2 and 120),
  timezone text not null default 'Asia/Kolkata',
  currency_code text not null default 'INR'
    check (currency_code ~ '^[A-Z]{3}$'),
  status text not null default 'active'
    check (status in ('active', 'suspended', 'closed')),
  created_by uuid not null references auth.users(id) on delete restrict,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create table if not exists public.restaurant_memberships (
  id uuid primary key default gen_random_uuid(),
  restaurant_id uuid not null references public.restaurants(id) on delete restrict,
  user_id uuid not null references auth.users(id) on delete restrict,
  role text not null check (role in ('owner', 'manager', 'cashier', 'server', 'kitchen')),
  permissions jsonb not null default '{}'::jsonb
    check (jsonb_typeof(permissions) = 'object'),
  status text not null default 'active'
    check (status in ('invited', 'active', 'suspended')),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (restaurant_id, user_id),
  unique (restaurant_id, id)
);

create index if not exists restaurant_memberships_user_idx
  on public.restaurant_memberships(user_id, status);

create index if not exists restaurant_memberships_restaurant_idx
  on public.restaurant_memberships(restaurant_id, status, role);

create table if not exists public.pos_devices (
  id uuid primary key default gen_random_uuid(),
  restaurant_id uuid not null references public.restaurants(id) on delete restrict,
  display_name text not null check (char_length(trim(display_name)) between 1 and 80),
  app_role text not null check (app_role in ('master', 'billing', 'waiter', 'kitchen')),
  platform text not null default 'android'
    check (platform in ('android', 'ios', 'web', 'other')),
  app_version text,
  status text not null default 'pending'
    check (status in ('pending', 'active', 'revoked')),
  registered_by uuid not null references auth.users(id) on delete restrict,
  last_seen_at timestamptz,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (restaurant_id, id)
);

create index if not exists pos_devices_restaurant_status_idx
  on public.pos_devices(restaurant_id, status, app_role);

create table if not exists public.audit_events (
  id uuid primary key default gen_random_uuid(),
  restaurant_id uuid not null references public.restaurants(id) on delete restrict,
  actor_user_id uuid references auth.users(id) on delete set null,
  device_id uuid,
  action text not null check (char_length(trim(action)) between 1 and 120),
  entity_type text,
  entity_id text,
  details jsonb not null default '{}'::jsonb
    check (jsonb_typeof(details) = 'object'),
  created_at timestamptz not null default now(),
  foreign key (restaurant_id, device_id)
    references public.pos_devices(restaurant_id, id) on delete restrict
);

create index if not exists audit_events_restaurant_created_idx
  on public.audit_events(restaurant_id, created_at desc);

-- Durable server-side receipt ledger for idempotent device uploads.
-- Writes are intentionally reserved for trusted backend/service-role code;
-- Flutter clients must never receive a service-role key.
create table if not exists public.sync_operation_receipts (
  id uuid primary key default gen_random_uuid(),
  restaurant_id uuid not null references public.restaurants(id) on delete restrict,
  device_id uuid not null,
  actor_user_id uuid references auth.users(id) on delete set null,
  idempotency_key text not null check (char_length(idempotency_key) between 8 and 160),
  entity_type text not null check (char_length(entity_type) between 1 and 80),
  entity_id text not null check (char_length(entity_id) between 1 and 160),
  operation text not null check (operation in ('upsert', 'delete', 'command')),
  schema_version integer not null check (schema_version > 0),
  payload jsonb not null check (jsonb_typeof(payload) = 'object'),
  outcome text not null default 'accepted'
    check (outcome in ('accepted', 'rejected')),
  response jsonb not null default '{}'::jsonb
    check (jsonb_typeof(response) = 'object'),
  created_at timestamptz not null default now(),
  unique (restaurant_id, device_id, idempotency_key),
  foreign key (restaurant_id, device_id)
    references public.pos_devices(restaurant_id, id) on delete restrict
);

create index if not exists sync_operation_receipts_restaurant_created_idx
  on public.sync_operation_receipts(restaurant_id, created_at);

-- Durable cloud-to-device change feed. Realtime is only a wake-up mechanism;
-- clients must be able to replay this table using a server-issued cursor.
create table if not exists public.cloud_change_events (
  sequence_id bigint generated always as identity primary key,
  id uuid not null default gen_random_uuid() unique,
  restaurant_id uuid not null references public.restaurants(id) on delete restrict,
  entity_type text not null check (char_length(entity_type) between 1 and 80),
  entity_id text not null check (char_length(entity_id) between 1 and 160),
  operation text not null check (operation in ('upsert', 'delete', 'command')),
  schema_version integer not null check (schema_version > 0),
  payload jsonb not null check (jsonb_typeof(payload) = 'object'),
  created_at timestamptz not null default now()
);

create index if not exists cloud_change_events_restaurant_cursor_idx
  on public.cloud_change_events(restaurant_id, sequence_id);

-- Security-definer membership helpers avoid recursive RLS policy evaluation.
create or replace function public.is_restaurant_member(p_restaurant_id uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select exists (
    select 1
    from public.restaurant_memberships m
    join public.restaurants r on r.id = m.restaurant_id
    where m.restaurant_id = p_restaurant_id
      and m.user_id = (select auth.uid())
      and m.status = 'active'
      and r.status = 'active'
  );
$$;

create or replace function public.has_restaurant_role(
  p_restaurant_id uuid,
  p_roles text[]
)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select exists (
    select 1
    from public.restaurant_memberships m
    join public.restaurants r on r.id = m.restaurant_id
    where m.restaurant_id = p_restaurant_id
      and m.user_id = (select auth.uid())
      and m.status = 'active'
      and m.role = any(p_roles)
      and r.status = 'active'
  );
$$;

revoke all on function public.is_restaurant_member(uuid) from public;
revoke all on function public.has_restaurant_role(uuid, text[]) from public;
grant execute on function public.is_restaurant_member(uuid) to authenticated;
grant execute on function public.has_restaurant_role(uuid, text[]) to authenticated;

-- Bootstrap is the only client-side path that creates a restaurant and its
-- initial owner membership. The caller cannot assign themselves another role.
create or replace function public.create_restaurant(
  p_name text,
  p_timezone text default 'Asia/Kolkata',
  p_currency_code text default 'INR'
)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_user_id uuid := (select auth.uid());
  v_restaurant_id uuid;
  v_name text := trim(coalesce(p_name, ''));
  v_timezone text := trim(coalesce(p_timezone, 'Asia/Kolkata'));
  v_currency text := upper(trim(coalesce(p_currency_code, 'INR')));
begin
  if v_user_id is null then
    raise exception 'Authentication required' using errcode = '28000';
  end if;
  if char_length(v_name) < 2 or char_length(v_name) > 120 then
    raise exception 'Restaurant name must contain 2 to 120 characters' using errcode = '22023';
  end if;
  if char_length(v_timezone) < 1 or char_length(v_timezone) > 80 then
    raise exception 'Invalid timezone' using errcode = '22023';
  end if;
  if v_currency !~ '^[A-Z]{3}$' then
    raise exception 'Currency must be a three-letter ISO code' using errcode = '22023';
  end if;

  insert into public.restaurants(name, timezone, currency_code, created_by)
  values (v_name, v_timezone, v_currency, v_user_id)
  returning id into v_restaurant_id;

  insert into public.restaurant_memberships(restaurant_id, user_id, role, status)
  values (v_restaurant_id, v_user_id, 'owner', 'active');

  insert into public.audit_events(restaurant_id, actor_user_id, action, entity_type, entity_id)
  values (v_restaurant_id, v_user_id, 'restaurant_created', 'restaurant', v_restaurant_id::text);

  return v_restaurant_id;
end;
$$;

revoke all on function public.create_restaurant(text, text, text) from public;
grant execute on function public.create_restaurant(text, text, text) to authenticated;

-- Device registration is owner/manager-controlled. A device remains pending
-- until the trusted app onboarding flow completes its credential exchange.
create or replace function public.register_pos_device(
  p_restaurant_id uuid,
  p_display_name text,
  p_app_role text,
  p_platform text default 'android',
  p_app_version text default null
)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_user_id uuid := (select auth.uid());
  v_device_id uuid;
  v_name text := trim(coalesce(p_display_name, ''));
  v_role text := lower(trim(coalesce(p_app_role, '')));
  v_platform text := lower(trim(coalesce(p_platform, 'android')));
begin
  if v_user_id is null then
    raise exception 'Authentication required' using errcode = '28000';
  end if;
  if not public.has_restaurant_role(p_restaurant_id, array['owner', 'manager']) then
    raise exception 'Only an active owner or manager can register POS devices' using errcode = '42501';
  end if;
  if char_length(v_name) < 1 or char_length(v_name) > 80 then
    raise exception 'Device name must contain 1 to 80 characters' using errcode = '22023';
  end if;
  if v_role not in ('master', 'billing', 'waiter', 'kitchen') then
    raise exception 'Unsupported POS app role' using errcode = '22023';
  end if;
  if v_platform not in ('android', 'ios', 'web', 'other') then
    raise exception 'Unsupported device platform' using errcode = '22023';
  end if;

  insert into public.pos_devices(
    restaurant_id, display_name, app_role, platform, app_version, status, registered_by
  ) values (
    p_restaurant_id, v_name, v_role, v_platform, nullif(trim(coalesce(p_app_version, '')), ''),
    'pending', v_user_id
  ) returning id into v_device_id;

  insert into public.audit_events(
    restaurant_id, actor_user_id, action, entity_type, entity_id,
    details
  ) values (
    p_restaurant_id, v_user_id, 'pos_device_registered', 'pos_device', v_device_id::text,
    jsonb_build_object('display_name', v_name, 'app_role', v_role, 'status', 'pending')
  );

  return v_device_id;
end;
$$;

revoke all on function public.register_pos_device(uuid, text, text, text, text) from public;
grant execute on function public.register_pos_device(uuid, text, text, text, text) to authenticated;

alter table public.restaurants enable row level security;
alter table public.restaurant_memberships enable row level security;
alter table public.pos_devices enable row level security;
alter table public.audit_events enable row level security;
alter table public.sync_operation_receipts enable row level security;
alter table public.cloud_change_events enable row level security;

create policy restaurants_member_read
  on public.restaurants for select to authenticated
  using (public.is_restaurant_member(id));

create policy memberships_member_read
  on public.restaurant_memberships for select to authenticated
  using (public.is_restaurant_member(restaurant_id));

create policy devices_manager_read
  on public.pos_devices for select to authenticated
  using (public.has_restaurant_role(restaurant_id, array['owner', 'manager']));

create policy audit_manager_read
  on public.audit_events for select to authenticated
  using (public.has_restaurant_role(restaurant_id, array['owner', 'manager']));

create policy sync_receipts_member_read
  on public.sync_operation_receipts for select to authenticated
  using (public.is_restaurant_member(restaurant_id));

create policy cloud_changes_member_read
  on public.cloud_change_events for select to authenticated
  using (public.is_restaurant_member(restaurant_id));

-- No direct authenticated writes are granted for sync receipts or cloud events.
-- Trusted backend functions will validate each command and write these rows.
-- Explicitly deny client-side mutations even if project-level default grants change.
revoke insert, update, delete, truncate, references, trigger
  on public.restaurants, public.restaurant_memberships, public.pos_devices,
     public.audit_events, public.sync_operation_receipts, public.cloud_change_events
  from anon, authenticated;

grant select on public.restaurants, public.restaurant_memberships,
  public.pos_devices, public.audit_events, public.sync_operation_receipts,
  public.cloud_change_events to authenticated;

commit;
