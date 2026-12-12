-- HCM-PR4: provider authorization, sandbox certification and live-activation gates.
begin;

create table if not exists public.hotel_channel_provider_authorizations (
  id uuid primary key default gen_random_uuid(),
  hotel_id uuid not null references public.hotel_properties(id) on delete cascade,
  connection_id uuid not null unique,
  provider text not null check (provider in ('booking_com','expedia','agoda')),
  authorization_status text not null default 'not_authorized'
    check (authorization_status in ('not_authorized','pending','authorized','revoked','expired')),
  sandbox_status text not null default 'not_tested'
    check (sandbox_status in ('not_tested','running','passed','failed')),
  provider_account_reference text,
  authorized_scopes text[] not null default '{}',
  authorized_at timestamptz,
  authorization_expires_at timestamptz,
  last_sandbox_test_at timestamptz,
  last_sandbox_error text,
  adapter_version text,
  metadata jsonb not null default '{}'::jsonb check (jsonb_typeof(metadata)='object'),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  foreign key (hotel_id,connection_id)
    references public.hotel_channel_connections(hotel_id,id) on delete cascade,
  check (authorization_status <> 'authorized' or authorized_at is not null),
  check (sandbox_status <> 'passed' or last_sandbox_test_at is not null)
);

create table if not exists public.hotel_channel_provider_sync_runs (
  id uuid primary key default gen_random_uuid(),
  hotel_id uuid not null references public.hotel_properties(id) on delete cascade,
  connection_id uuid not null,
  provider text not null check (provider in ('booking_com','expedia','agoda')),
  operation text not null check (operation in ('health_check','reservation_pull','availability_push','rate_push','cancellation_push','modification_push')),
  execution_mode text not null check (execution_mode in ('mock','sandbox','live')),
  status text not null check (status in ('queued','running','succeeded','failed','blocked')),
  provider_request_id text,
  error_category text check (error_category is null or error_category in ('authentication','authorization','validation','rate_limit','timeout','provider_unavailable','mapping','unknown')),
  error_code text,
  error_message text,
  request_summary jsonb not null default '{}'::jsonb check (jsonb_typeof(request_summary)='object'),
  response_summary jsonb not null default '{}'::jsonb check (jsonb_typeof(response_summary)='object'),
  started_at timestamptz not null default now(),
  completed_at timestamptz,
  created_by uuid references auth.users(id) on delete set null,
  foreign key (hotel_id,connection_id)
    references public.hotel_channel_connections(hotel_id,id) on delete cascade
);

create index if not exists hotel_channel_provider_auth_hotel_idx
  on public.hotel_channel_provider_authorizations(hotel_id,authorization_status,sandbox_status);
create index if not exists hotel_channel_provider_runs_recent_idx
  on public.hotel_channel_provider_sync_runs(hotel_id,connection_id,started_at desc);

alter table public.hotel_channel_provider_authorizations enable row level security;
alter table public.hotel_channel_provider_sync_runs enable row level security;
revoke all on public.hotel_channel_provider_authorizations,public.hotel_channel_provider_sync_runs from anon,authenticated;
grant select on public.hotel_channel_provider_authorizations,public.hotel_channel_provider_sync_runs to authenticated;
grant all on public.hotel_channel_provider_authorizations,public.hotel_channel_provider_sync_runs to service_role;

drop policy if exists hotel_channel_provider_auth_admin_read on public.hotel_channel_provider_authorizations;
create policy hotel_channel_provider_auth_admin_read on public.hotel_channel_provider_authorizations
  for select to authenticated using (public.has_hotel_admin_access(hotel_id));
drop policy if exists hotel_channel_provider_runs_admin_read on public.hotel_channel_provider_sync_runs;
create policy hotel_channel_provider_runs_admin_read on public.hotel_channel_provider_sync_runs
  for select to authenticated using (public.has_hotel_admin_access(hotel_id));

-- The only supported transition into live mode is server-side and requires both
-- partner authorization and a recorded successful provider sandbox certification.
create or replace function public.hotel_channel_activate_live_connection(p_connection_id uuid)
returns jsonb
language plpgsql
security definer
set search_path=''
as $function$
declare
  v_connection public.hotel_channel_connections%rowtype;
  v_authorization public.hotel_channel_provider_authorizations%rowtype;
begin
  select * into v_connection
    from public.hotel_channel_connections
   where id=p_connection_id
   for update;
  if not found then raise exception 'Channel connection not found' using errcode='P0002'; end if;

  select * into v_authorization
    from public.hotel_channel_provider_authorizations
   where hotel_id=v_connection.hotel_id and connection_id=v_connection.id
   for update;
  if not found
     or v_authorization.authorization_status<>'authorized'
     or v_authorization.authorized_at is null
     or (v_authorization.authorization_expires_at is not null and v_authorization.authorization_expires_at<=now()) then
    raise exception 'Provider authorization is missing, revoked or expired; live activation is blocked' using errcode='42501';
  end if;
  if v_authorization.sandbox_status<>'passed' or v_authorization.last_sandbox_test_at is null then
    raise exception 'Provider sandbox certification must pass before live activation' using errcode='42501';
  end if;
  if not exists(select 1 from public.integration_credentials where connection_id=v_connection.id and hotel_id=v_connection.hotel_id) then
    raise exception 'Encrypted provider credentials are required before live activation' using errcode='42501';
  end if;

  update public.hotel_channel_connections
     set connection_mode='live',status='pending',last_error=null,updated_at=now()
   where id=v_connection.id;
  return jsonb_build_object('ok',true,'connection_id',v_connection.id,'connection_mode','live','status','pending',
    'message','Provider authorization and sandbox certification verified. Run a live health check to confirm connectivity.');
end;
$function$;

revoke all on function public.hotel_channel_activate_live_connection(uuid) from public,anon,authenticated;
grant execute on function public.hotel_channel_activate_live_connection(uuid) to service_role;

commit;
