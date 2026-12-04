-- Per-device bearer credentials for trusted cloud sync.
-- Only SHA-256 hashes are stored; plaintext tokens are returned once at issuance.
begin;
create table if not exists public.pos_device_credentials (
  device_id uuid primary key,
  restaurant_id uuid not null,
  token_hash text not null unique check (token_hash ~ '^[0-9a-f]{64}$'),
  token_version integer not null default 1 check (token_version > 0),
  expires_at timestamptz,
  revoked_at timestamptz,
  last_used_at timestamptz,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  foreign key (restaurant_id, device_id)
    references public.pos_devices(restaurant_id, id) on delete restrict
);
create index if not exists pos_device_credentials_restaurant_idx
  on public.pos_device_credentials(restaurant_id, revoked_at);
alter table public.pos_device_credentials enable row level security;
revoke all on public.pos_device_credentials from public, anon, authenticated;
grant select, insert, update, delete on public.pos_device_credentials to service_role;

create or replace function public.set_pos_device_credential(
  p_restaurant_id uuid, p_device_id uuid, p_token_hash text, p_expires_at timestamptz default null
)
returns integer
language plpgsql security definer set search_path = ''
as $$
declare v_version integer;
begin
  if auth.role() <> 'service_role' then
    raise exception 'Trusted service required' using errcode = '42501';
  end if;
  if p_token_hash is null or p_token_hash !~ '^[0-9a-f]{64}$' then
    raise exception 'Invalid credential hash' using errcode = '22023';
  end if;
  if not exists (select 1 from public.pos_devices d where d.id=p_device_id
      and d.restaurant_id=p_restaurant_id and d.status='active') then
    raise exception 'Active device required' using errcode = '42501';
  end if;
  insert into public.pos_device_credentials(device_id,restaurant_id,token_hash,expires_at)
  values(p_device_id,p_restaurant_id,p_token_hash,p_expires_at)
  on conflict(device_id) do update set
    token_hash=excluded.token_hash,
    token_version=public.pos_device_credentials.token_version+1,
    expires_at=excluded.expires_at, revoked_at=null, last_used_at=null, updated_at=now()
  returning token_version into v_version;
  return v_version;
end;
$$;

create or replace function public.revoke_pos_device_credential(
  p_restaurant_id uuid, p_device_id uuid
)
returns boolean
language plpgsql security definer set search_path = ''
as $$
declare v_count integer;
begin
  if auth.role() <> 'service_role' then
    raise exception 'Trusted service required' using errcode = '42501';
  end if;
  update public.pos_device_credentials set revoked_at=coalesce(revoked_at,now()),updated_at=now()
   where restaurant_id=p_restaurant_id and device_id=p_device_id and revoked_at is null;
  get diagnostics v_count = row_count;
  return v_count=1;
end;
$$;

create or replace function public.verify_pos_device_credential(
  p_restaurant_id uuid, p_device_id uuid, p_token_hash text
)
returns boolean
language plpgsql security definer set search_path = ''
as $$
declare v_count integer;
begin
  if auth.role() <> 'service_role' then
    raise exception 'Trusted service required' using errcode = '42501';
  end if;
  update public.pos_device_credentials c set last_used_at=now(),updated_at=now()
   where c.restaurant_id=p_restaurant_id and c.device_id=p_device_id
     and c.token_hash=p_token_hash and c.revoked_at is null
     and (c.expires_at is null or c.expires_at>now())
     and exists(select 1 from public.pos_devices d where d.id=c.device_id
       and d.restaurant_id=c.restaurant_id and d.status='active');
  get diagnostics v_count = row_count;
  return v_count = 1;
end;
$$;

revoke all on function public.set_pos_device_credential(uuid,uuid,text,timestamptz) from public,anon,authenticated;
revoke all on function public.revoke_pos_device_credential(uuid,uuid) from public,anon,authenticated;
revoke all on function public.verify_pos_device_credential(uuid,uuid,text) from public,anon,authenticated;
grant execute on function public.set_pos_device_credential(uuid,uuid,text,timestamptz) to service_role;
grant execute on function public.revoke_pos_device_credential(uuid,uuid) to service_role;
grant execute on function public.verify_pos_device_credential(uuid,uuid,text) to service_role;
commit;
