-- HCM-PR1: secure hotel channel manager foundation.
begin;

create table if not exists public.hotel_channel_connections (
  id uuid primary key default gen_random_uuid(),
  hotel_id uuid not null references public.hotel_properties(id) on delete cascade,
  provider text not null check (provider in ('booking_com','expedia','agoda')),
  connection_mode text not null default 'mock' check (connection_mode in ('mock','sandbox','live')),
  external_property_id text,
  status text not null default 'disconnected'
    check (status in ('connected','disconnected','pending','error')),
  last_error text,
  last_tested_at timestamptz,
  metadata jsonb not null default '{}'::jsonb check (jsonb_typeof(metadata) = 'object'),
  created_by uuid references auth.users(id) on delete set null,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (hotel_id, provider),
  unique (hotel_id, id)
);

create table if not exists public.hotel_channel_room_mappings (
  id uuid primary key default gen_random_uuid(),
  hotel_id uuid not null references public.hotel_properties(id) on delete cascade,
  connection_id uuid not null,
  room_type_id uuid not null,
  external_room_type_id text not null check (char_length(trim(external_room_type_id)) between 1 and 160),
  external_room_type_name text,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (hotel_id, id),
  unique (connection_id, room_type_id),
  foreign key (hotel_id, connection_id)
    references public.hotel_channel_connections(hotel_id, id) on delete cascade,
  foreign key (hotel_id, room_type_id)
    references public.hotel_room_types(hotel_id, id) on delete restrict
);

-- Ciphertext only. The encryption key is supplied to the Edge Function as a secret
-- and is never stored in this table or returned to authenticated clients.
create table if not exists public.integration_credentials (
  id uuid primary key default gen_random_uuid(),
  hotel_id uuid not null references public.hotel_properties(id) on delete cascade,
  connection_id uuid not null,
  ciphertext text not null,
  nonce text not null,
  key_version text not null default 'v1',
  updated_at timestamptz not null default now(),
  unique (connection_id),
  foreign key (hotel_id, connection_id)
    references public.hotel_channel_connections(hotel_id, id) on delete cascade
);

create table if not exists public.integration_sync_logs (
  id bigint generated always as identity primary key,
  hotel_id uuid not null references public.hotel_properties(id) on delete cascade,
  connection_id uuid,
  provider text not null check (provider in ('booking_com','expedia','agoda')),
  event_type text not null,
  status text not null check (status in ('success','warning','error','pending')),
  message text not null,
  details jsonb not null default '{}'::jsonb check (jsonb_typeof(details) = 'object'),
  actor_user_id uuid references auth.users(id) on delete set null,
  created_at timestamptz not null default now(),
  foreign key (hotel_id, connection_id)
    references public.hotel_channel_connections(hotel_id, id) on delete set null
);

create index if not exists hotel_channel_connections_hotel_idx
  on public.hotel_channel_connections(hotel_id, status, updated_at desc);
create index if not exists hotel_channel_room_mappings_hotel_idx
  on public.hotel_channel_room_mappings(hotel_id, connection_id);
create index if not exists integration_sync_logs_recent_idx
  on public.integration_sync_logs(hotel_id, created_at desc);
create index if not exists integration_sync_logs_connection_idx
  on public.integration_sync_logs(connection_id, created_at desc);

alter table public.hotel_channel_connections enable row level security;
alter table public.hotel_channel_room_mappings enable row level security;
alter table public.integration_credentials enable row level security;
alter table public.integration_sync_logs enable row level security;

revoke all on public.hotel_channel_connections from anon;
revoke all on public.hotel_channel_room_mappings from anon;
revoke all on public.integration_credentials from anon, authenticated;
revoke all on public.integration_sync_logs from anon;

grant select on public.hotel_channel_connections to authenticated;
grant select on public.hotel_channel_room_mappings to authenticated;
grant select on public.integration_sync_logs to authenticated;
grant all on public.hotel_channel_connections to service_role;
grant all on public.hotel_channel_room_mappings to service_role;
grant all on public.integration_credentials to service_role;
grant all on public.integration_sync_logs to service_role;

drop policy if exists hotel_channel_connections_member_read on public.hotel_channel_connections;
create policy hotel_channel_connections_member_read
  on public.hotel_channel_connections for select to authenticated
  using (public.is_hotel_member(hotel_id));

drop policy if exists hotel_channel_room_mappings_member_read on public.hotel_channel_room_mappings;
create policy hotel_channel_room_mappings_member_read
  on public.hotel_channel_room_mappings for select to authenticated
  using (public.is_hotel_member(hotel_id));

drop policy if exists integration_sync_logs_admin_read on public.integration_sync_logs;
create policy integration_sync_logs_admin_read
  on public.integration_sync_logs for select to authenticated
  using (public.has_hotel_admin_access(hotel_id));

-- No authenticated policy is created for integration_credentials: even hotel
-- administrators must use the server-side Edge Function and cannot read ciphertext.

commit;
