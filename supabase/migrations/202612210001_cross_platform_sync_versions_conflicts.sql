-- Cross-platform sync contract: entity versions and explicit conflict ledger.
-- Additive only. Existing queues, receipts and change-feed sequence remain canonical.
begin;

create table if not exists public.sync_entity_versions (
  tenant_type text not null check (tenant_type in ('restaurant','hotel')),
  tenant_id uuid not null,
  entity_type text not null check (char_length(entity_type) between 1 and 80),
  entity_id text not null check (char_length(entity_id) between 1 and 160),
  entity_version bigint not null default 1 check (entity_version > 0),
  last_event_id text not null check (char_length(last_event_id) between 8 and 160),
  last_device_id uuid,
  updated_at timestamptz not null default now(),
  primary key (tenant_type, tenant_id, entity_type, entity_id)
);

create index if not exists sync_entity_versions_updated_idx
  on public.sync_entity_versions (tenant_type, tenant_id, updated_at desc);

create table if not exists public.sync_entity_conflicts (
  id uuid primary key default gen_random_uuid(),
  tenant_type text not null check (tenant_type in ('restaurant','hotel')),
  tenant_id uuid not null,
  entity_type text not null,
  entity_id text not null,
  event_id text not null,
  source_device_id uuid,
  expected_version bigint not null check (expected_version >= 0),
  server_version bigint not null check (server_version >= 0),
  conflict_kind text not null check (conflict_kind in
    ('version_mismatch','concurrent_update','financial_duplicate','room_overlap','stale_delete','manual_review')),
  local_payload jsonb not null default '{}'::jsonb check (jsonb_typeof(local_payload)='object'),
  server_payload jsonb not null default '{}'::jsonb check (jsonb_typeof(server_payload)='object'),
  status text not null default 'open' check (status in ('open','resolved','rejected')),
  resolution text check (resolution in ('keep_server','apply_local','manual_merge','discard_local')),
  resolved_by uuid references auth.users(id),
  resolved_at timestamptz,
  created_at timestamptz not null default now(),
  unique (tenant_type, tenant_id, event_id),
  check ((status='open' and resolution is null and resolved_by is null and resolved_at is null)
      or (status<>'open' and resolution is not null and resolved_by is not null and resolved_at is not null))
);

create index if not exists sync_entity_conflicts_open_idx
  on public.sync_entity_conflicts (tenant_type, tenant_id, created_at desc)
  where status='open';

alter table public.sync_entity_versions enable row level security;
alter table public.sync_entity_conflicts enable row level security;
revoke all on public.sync_entity_versions, public.sync_entity_conflicts from public, anon, authenticated;
grant select, insert, update on public.sync_entity_versions to service_role;
grant select, insert, update on public.sync_entity_conflicts to service_role;

-- Atomic compare-and-advance. Call only from trusted server-side ingestion after
-- tenant/device authentication. A stale event is recorded as a conflict and
-- never overwrites the current version.
create or replace function public.advance_sync_entity_version(
  p_tenant_type text,
  p_tenant_id uuid,
  p_entity_type text,
  p_entity_id text,
  p_event_id text,
  p_device_id uuid,
  p_expected_version bigint,
  p_payload jsonb,
  p_conflict_kind text default 'version_mismatch'
) returns jsonb
language plpgsql
security definer
set search_path=''
as $$
declare
  v_version bigint;
  v_conflict_id uuid;
begin
  if p_tenant_type not in ('restaurant','hotel')
     or p_tenant_id is null
     or p_entity_type is null or char_length(p_entity_type) not between 1 and 80
     or p_entity_id is null or char_length(p_entity_id) not between 1 and 160
     or p_event_id is null or char_length(p_event_id) not between 8 and 160
     or p_expected_version is null or p_expected_version < 0
     or p_payload is null or jsonb_typeof(p_payload)<>'object'
     or p_conflict_kind not in ('version_mismatch','concurrent_update','financial_duplicate','room_overlap','stale_delete','manual_review') then
    raise exception 'Invalid sync version request' using errcode='22023';
  end if;

  insert into public.sync_entity_versions(
    tenant_type,tenant_id,entity_type,entity_id,entity_version,last_event_id,last_device_id
  ) values (p_tenant_type,p_tenant_id,p_entity_type,p_entity_id,0,'initial-seed',null)
  on conflict do nothing;

  select entity_version into v_version
    from public.sync_entity_versions
   where tenant_type=p_tenant_type and tenant_id=p_tenant_id
     and entity_type=p_entity_type and entity_id=p_entity_id
   for update;

  if v_version <> p_expected_version then
    insert into public.sync_entity_conflicts(
      tenant_type,tenant_id,entity_type,entity_id,event_id,source_device_id,
      expected_version,server_version,conflict_kind,local_payload
    ) values (
      p_tenant_type,p_tenant_id,p_entity_type,p_entity_id,p_event_id,p_device_id,
      p_expected_version,v_version,p_conflict_kind,p_payload
    ) on conflict (tenant_type,tenant_id,event_id) do nothing
    returning id into v_conflict_id;

    return jsonb_build_object(
      'status','conflict',
      'conflict_id',v_conflict_id,
      'expected_version',p_expected_version,
      'server_version',v_version
    );
  end if;

  update public.sync_entity_versions
     set entity_version=v_version+1,
         last_event_id=p_event_id,
         last_device_id=p_device_id,
         updated_at=now()
   where tenant_type=p_tenant_type and tenant_id=p_tenant_id
     and entity_type=p_entity_type and entity_id=p_entity_id;

  return jsonb_build_object('status','accepted','entity_version',v_version+1);
end;
$$;

revoke all on function public.advance_sync_entity_version(text,uuid,text,text,text,uuid,bigint,jsonb,text)
  from public,anon,authenticated;
grant execute on function public.advance_sync_entity_version(text,uuid,text,text,text,uuid,bigint,jsonb,text)
  to service_role;

commit;
