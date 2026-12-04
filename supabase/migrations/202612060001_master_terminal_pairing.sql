-- Short-lived, single-use pairing codes for Master-to-companion terminal enrollment.
-- Pairing codes and device tokens are stored only as SHA-256 hashes.
begin;

create table if not exists public.pos_device_pairing_codes (
  id uuid primary key default gen_random_uuid(),
  restaurant_id uuid not null references public.restaurants(id) on delete restrict,
  code_hash text not null unique check (code_hash ~ '^[0-9a-f]{64}$'),
  app_role text not null check (app_role in ('billing','waiter','kitchen')),
  platform text not null check (platform in ('android','ios','web','other')),
  display_name text not null check (char_length(trim(display_name)) between 1 and 80),
  created_by uuid not null references auth.users(id) on delete restrict,
  expires_at timestamptz not null,
  claimed_at timestamptz,
  claimed_device_id uuid,
  failed_attempts integer not null default 0 check (failed_attempts between 0 and 10),
  created_at timestamptz not null default now(),
  foreign key (restaurant_id, claimed_device_id)
    references public.pos_devices(restaurant_id,id) on delete restrict
);
create index if not exists pos_device_pairing_codes_expiry_idx
  on public.pos_device_pairing_codes(expires_at) where claimed_at is null;
alter table public.pos_device_pairing_codes enable row level security;
revoke all on public.pos_device_pairing_codes from public, anon, authenticated;
grant select, insert, update, delete on public.pos_device_pairing_codes to service_role;

create or replace function public.create_pos_device_pairing(
  p_restaurant_id uuid,
  p_code_hash text,
  p_app_role text,
  p_platform text,
  p_display_name text,
  p_created_by uuid,
  p_expires_at timestamptz
)
returns uuid
language plpgsql security definer set search_path = ''
as $$
declare v_id uuid;
begin
  if auth.role() <> 'service_role' then
    raise exception 'Trusted service required' using errcode='42501';
  end if;
  if p_code_hash is null or p_code_hash !~ '^[0-9a-f]{64}$'
     or p_app_role not in ('billing','waiter','kitchen')
     or p_platform not in ('android','ios','web','other')
     or char_length(trim(coalesce(p_display_name,''))) not between 1 and 80
     or p_created_by is null
     or p_expires_at <= now()
     or p_expires_at > now() + interval '10 minutes' then
    raise exception 'Invalid pairing request' using errcode='22023';
  end if;
  if not exists(select 1 from public.restaurants r where r.id=p_restaurant_id and r.status='active') then
    raise exception 'Restaurant is not approved and active' using errcode='42501';
  end if;
  if not public.restaurant_has_app_entitlement(p_restaurant_id,p_app_role) then
    raise exception 'Active subscription app entitlement required' using errcode='42501';
  end if;
  if not exists(select 1 from public.pos_devices d where d.restaurant_id=p_restaurant_id
      and d.app_role='master' and d.status='active') then
    raise exception 'An active Master POS is required for terminal pairing' using errcode='42501';
  end if;
  insert into public.pos_device_pairing_codes(
    restaurant_id,code_hash,app_role,platform,display_name,created_by,expires_at
  ) values(
    p_restaurant_id,p_code_hash,p_app_role,p_platform,trim(p_display_name),p_created_by,p_expires_at
  ) returning id into v_id;
  return v_id;
end;
$$;

create or replace function public.claim_pos_device_pairing(
  p_code_hash text,
  p_token_hash text,
  p_expected_app_role text
)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_pairing public.pos_device_pairing_codes%rowtype;
  v_device_id uuid;
  v_version integer;
begin
  if auth.role() <> 'service_role' then
    raise exception 'Trusted service required' using errcode='42501';
  end if;
  if p_code_hash is null or p_code_hash !~ '^[0-9a-f]{64}
    raise exception 'Invalid pairing credentials' using errcode='22023';
  end if;

  select * into v_pairing from public.pos_device_pairing_codes
   where code_hash=p_code_hash for update;
  if not found then
    raise exception 'Pairing code is invalid or expired' using errcode='P0002';
  end if;
  if v_pairing.claimed_at is not null or v_pairing.expires_at <= now()
     or v_pairing.failed_attempts >= 10 then
    raise exception 'Pairing code is invalid, expired or already used' using errcode='42501';
  end if;
  -- Count a wrong-terminal attempt while holding the pairing row lock. This
  -- prevents parallel claims from bypassing the attempt limit or consuming a code.
  if v_pairing.app_role <> p_expected_app_role then
    update public.pos_device_pairing_codes
       set failed_attempts = least(failed_attempts + 1, 10)
     where id = v_pairing.id;
    return jsonb_build_object('error','wrong_terminal');
  end if;
  if not exists(select 1 from public.restaurants r where r.id=v_pairing.restaurant_id and r.status='active')
     or not public.restaurant_has_app_entitlement(v_pairing.restaurant_id,v_pairing.app_role)
     or not exists(select 1 from public.pos_devices d where d.restaurant_id=v_pairing.restaurant_id
       and d.app_role='master' and d.status='active') then
    raise exception 'Restaurant, subscription or Master POS is no longer eligible' using errcode='42501';
  end if;

  insert into public.pos_devices(
    restaurant_id,display_name,app_role,platform,status,registered_by
  ) values(
    v_pairing.restaurant_id,v_pairing.display_name,v_pairing.app_role,
    v_pairing.platform,'active',v_pairing.created_by
  ) returning id into v_device_id;

  insert into public.pos_device_credentials(device_id,restaurant_id,token_hash)
  values(v_device_id,v_pairing.restaurant_id,p_token_hash)
  returning token_version into v_version;

  update public.pos_device_pairing_codes
     set claimed_at=now(),claimed_device_id=v_device_id
   where id=v_pairing.id and claimed_at is null;

  insert into public.audit_events(
    restaurant_id,actor_user_id,device_id,action,entity_type,entity_id,details
  ) values(
    v_pairing.restaurant_id,v_pairing.created_by,v_device_id,
    'pos_device_paired','pos_device',v_device_id::text,
    jsonb_build_object('app_role',v_pairing.app_role,'pairing_id',v_pairing.id)
  );

  return jsonb_build_object(
    'restaurant_id',v_pairing.restaurant_id,
    'device_id',v_device_id,
    'token_version',v_version,
    'app_role',v_pairing.app_role
  );
end;
$$;

revoke all on function public.create_pos_device_pairing(uuid,text,text,text,text,uuid,timestamptz) from public,anon,authenticated;
revoke all on function public.claim_pos_device_pairing(text,text,text) from public,anon,authenticated;
grant execute on function public.create_pos_device_pairing(uuid,text,text,text,text,uuid,timestamptz) to service_role;
grant execute on function public.claim_pos_device_pairing(text,text,text) to service_role;

commit;

     or p_token_hash is null or p_token_hash !~ '^[0-9a-f]{64}
    raise exception 'Invalid pairing credentials' using errcode='22023';
  end if;

  select * into v_pairing from public.pos_device_pairing_codes
   where code_hash=p_code_hash for update;
  if not found then
    raise exception 'Pairing code is invalid or expired' using errcode='P0002';
  end if;
  if v_pairing.claimed_at is not null or v_pairing.expires_at <= now()
     or v_pairing.failed_attempts >= 10 then
    raise exception 'Pairing code is invalid, expired or already used' using errcode='42501';
  end if;
  if not exists(select 1 from public.restaurants r where r.id=v_pairing.restaurant_id and r.status='active')
     or not public.restaurant_has_app_entitlement(v_pairing.restaurant_id,v_pairing.app_role)
     or not exists(select 1 from public.pos_devices d where d.restaurant_id=v_pairing.restaurant_id
       and d.app_role='master' and d.status='active') then
    raise exception 'Restaurant, subscription or Master POS is no longer eligible' using errcode='42501';
  end if;

  insert into public.pos_devices(
    restaurant_id,display_name,app_role,platform,status,registered_by
  ) values(
    v_pairing.restaurant_id,v_pairing.display_name,v_pairing.app_role,
    v_pairing.platform,'active',v_pairing.created_by
  ) returning id into v_device_id;

  insert into public.pos_device_credentials(device_id,restaurant_id,token_hash)
  values(v_device_id,v_pairing.restaurant_id,p_token_hash)
  returning token_version into v_version;

  update public.pos_device_pairing_codes
     set claimed_at=now(),claimed_device_id=v_device_id
   where id=v_pairing.id and claimed_at is null;

  insert into public.audit_events(
    restaurant_id,actor_user_id,device_id,action,entity_type,entity_id,details
  ) values(
    v_pairing.restaurant_id,v_pairing.created_by,v_device_id,
    'pos_device_paired','pos_device',v_device_id::text,
    jsonb_build_object('app_role',v_pairing.app_role,'pairing_id',v_pairing.id)
  );

  return jsonb_build_object(
    'restaurant_id',v_pairing.restaurant_id,
    'device_id',v_device_id,
    'token_version',v_version,
    'app_role',v_pairing.app_role
  );
end;
$$;

revoke all on function public.create_pos_device_pairing(uuid,text,text,text,text,uuid,timestamptz) from public,anon,authenticated;
revoke all on function public.claim_pos_device_pairing(text,text) from public,anon,authenticated;
grant execute on function public.create_pos_device_pairing(uuid,text,text,text,text,uuid,timestamptz) to service_role;
grant execute on function public.claim_pos_device_pairing(text,text) to service_role;

commit;

     or p_expected_app_role not in ('billing','waiter','kitchen') then
    raise exception 'Invalid pairing credentials' using errcode='22023';
  end if;

  select * into v_pairing from public.pos_device_pairing_codes
   where code_hash=p_code_hash for update;
  if not found then
    raise exception 'Pairing code is invalid or expired' using errcode='P0002';
  end if;
  if v_pairing.claimed_at is not null or v_pairing.expires_at <= now()
     or v_pairing.failed_attempts >= 10 then
    raise exception 'Pairing code is invalid, expired or already used' using errcode='42501';
  end if;
  if not exists(select 1 from public.restaurants r where r.id=v_pairing.restaurant_id and r.status='active')
     or not public.restaurant_has_app_entitlement(v_pairing.restaurant_id,v_pairing.app_role)
     or not exists(select 1 from public.pos_devices d where d.restaurant_id=v_pairing.restaurant_id
       and d.app_role='master' and d.status='active') then
    raise exception 'Restaurant, subscription or Master POS is no longer eligible' using errcode='42501';
  end if;

  insert into public.pos_devices(
    restaurant_id,display_name,app_role,platform,status,registered_by
  ) values(
    v_pairing.restaurant_id,v_pairing.display_name,v_pairing.app_role,
    v_pairing.platform,'active',v_pairing.created_by
  ) returning id into v_device_id;

  insert into public.pos_device_credentials(device_id,restaurant_id,token_hash)
  values(v_device_id,v_pairing.restaurant_id,p_token_hash)
  returning token_version into v_version;

  update public.pos_device_pairing_codes
     set claimed_at=now(),claimed_device_id=v_device_id
   where id=v_pairing.id and claimed_at is null;

  insert into public.audit_events(
    restaurant_id,actor_user_id,device_id,action,entity_type,entity_id,details
  ) values(
    v_pairing.restaurant_id,v_pairing.created_by,v_device_id,
    'pos_device_paired','pos_device',v_device_id::text,
    jsonb_build_object('app_role',v_pairing.app_role,'pairing_id',v_pairing.id)
  );

  return jsonb_build_object(
    'restaurant_id',v_pairing.restaurant_id,
    'device_id',v_device_id,
    'token_version',v_version,
    'app_role',v_pairing.app_role
  );
end;
$$;

revoke all on function public.create_pos_device_pairing(uuid,text,text,text,text,uuid,timestamptz) from public,anon,authenticated;
revoke all on function public.claim_pos_device_pairing(text,text) from public,anon,authenticated;
grant execute on function public.create_pos_device_pairing(uuid,text,text,text,text,uuid,timestamptz) to service_role;
grant execute on function public.claim_pos_device_pairing(text,text) to service_role;

commit;
