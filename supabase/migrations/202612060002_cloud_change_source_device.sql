-- Preserve the originating cloud terminal on every change-feed event so devices
-- can avoid replaying their own writes and enforce cross-terminal ownership safely.
begin;

alter table public.cloud_change_events
  add column if not exists source_device_id uuid;

update public.cloud_change_events c
   set source_device_id = r.device_id
  from public.sync_operation_receipts r
 where c.source_device_id is null
   and r.restaurant_id = c.restaurant_id
   and r.response ->> 'change_id' = c.id::text;

-- Fail safely if historical events cannot be attributed to a terminal.
ALTER TABLE public.cloud_change_events ALTER COLUMN source_device_id SET NOT NULL;

DO $$
BEGIN
  IF NOT EXISTS (
    SELECT 1 FROM pg_constraint WHERE conname = 'cloud_change_events_source_device_fk'
  ) THEN
    ALTER TABLE public.cloud_change_events
      ADD CONSTRAINT cloud_change_events_source_device_fk
      FOREIGN KEY (restaurant_id, source_device_id)
      REFERENCES public.pos_devices(restaurant_id, id) ON DELETE RESTRICT;
  END IF;
END $$;

create or replace function public.ingest_sync_operation(
  p_actor_user_id uuid,
  p_restaurant_id uuid,
  p_device_id uuid,
  p_idempotency_key text,
  p_entity_type text,
  p_entity_id text,
  p_operation text,
  p_schema_version integer,
  p_payload jsonb
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_existing public.sync_operation_receipts%rowtype;
  v_receipt_id uuid;
  v_change_id uuid;
  v_sequence_id bigint;
  v_app_role text;
begin
  if p_actor_user_id is null or p_restaurant_id is null or p_device_id is null then
    raise exception 'Actor, restaurant and device are required' using errcode = '22023';
  end if;
  if not exists (
    select 1
      from public.restaurant_memberships m
      join public.restaurants r on r.id = m.restaurant_id
     where m.restaurant_id = p_restaurant_id
       and m.user_id = p_actor_user_id
       and m.status = 'active'
       and r.status = 'active'
  ) then
    raise exception 'Active restaurant membership required' using errcode = '42501';
  end if;
  select d.app_role into v_app_role
    from public.pos_devices d
   where d.id = p_device_id
     and d.restaurant_id = p_restaurant_id
     and d.status = 'active';
  if not found then
    raise exception 'Active POS device required' using errcode = '42501';
  end if;
  if not public.restaurant_has_app_entitlement(p_restaurant_id, v_app_role) then
    raise exception 'An active subscription with this POS app entitlement is required' using errcode = '42501';
  end if;
  if p_idempotency_key is null or char_length(p_idempotency_key) not between 8 and 160 then
    raise exception 'Invalid idempotency key' using errcode = '22023';
  end if;
  if p_entity_type is null or char_length(p_entity_type) not between 1 and 80
     or p_entity_id is null or char_length(p_entity_id) not between 1 and 160 then
    raise exception 'Invalid entity identity' using errcode = '22023';
  end if;
  if p_operation not in ('upsert', 'delete', 'command')
     or p_schema_version is null or p_schema_version < 1
     or p_payload is null or jsonb_typeof(p_payload) <> 'object' then
    raise exception 'Invalid sync operation' using errcode = '22023';
  end if;

  insert into public.sync_operation_receipts(
    restaurant_id, device_id, actor_user_id, idempotency_key,
    entity_type, entity_id, operation, schema_version, payload, outcome
  ) values (
    p_restaurant_id, p_device_id, p_actor_user_id, p_idempotency_key,
    p_entity_type, p_entity_id, p_operation, p_schema_version, p_payload, 'accepted'
  )
  on conflict (restaurant_id, device_id, idempotency_key) do nothing
  returning id into v_receipt_id;

  if v_receipt_id is null then
    select * into v_existing
      from public.sync_operation_receipts
     where restaurant_id = p_restaurant_id
       and device_id = p_device_id
       and idempotency_key = p_idempotency_key;

    if v_existing.payload <> p_payload
       or v_existing.entity_type <> p_entity_type
       or v_existing.entity_id <> p_entity_id
       or v_existing.operation <> p_operation
       or v_existing.schema_version <> p_schema_version then
      raise exception 'Idempotency key was already used for a different operation' using errcode = '22023';
    end if;

    return jsonb_build_object(
      'status', 'duplicate',
      'receipt_id', v_existing.id,
      'change_id', v_existing.response -> 'change_id',
      'sequence_id', v_existing.response -> 'sequence_id'
    );
  end if;

  insert into public.cloud_change_events(
    restaurant_id, source_device_id, entity_type, entity_id, operation, schema_version, payload
  ) values (
    p_restaurant_id, p_device_id, p_entity_type, p_entity_id, p_operation, p_schema_version, p_payload
  )
  returning id, sequence_id into v_change_id, v_sequence_id;

  update public.sync_operation_receipts
     set response = jsonb_build_object(
       'change_id', v_change_id,
       'sequence_id', v_sequence_id
     )
   where id = v_receipt_id;

  update public.pos_devices set last_seen_at = now(), updated_at = now()
   where id = p_device_id and restaurant_id = p_restaurant_id;

  insert into public.audit_events(
    restaurant_id, actor_user_id, device_id, action, entity_type, entity_id
  ) values (
    p_restaurant_id, p_actor_user_id, p_device_id,
    'sync_operation_accepted', p_entity_type, p_entity_id
  );

  return jsonb_build_object(
    'status', 'accepted',
    'receipt_id', v_receipt_id,
    'change_id', v_change_id,
    'sequence_id', v_sequence_id
  );
end;
$$;

create or replace function public.read_cloud_changes(
  p_actor_user_id uuid,
  p_restaurant_id uuid,
  p_device_id uuid,
  p_after_sequence_id bigint default 0,
  p_limit integer default 100
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_changes jsonb;
  v_next_cursor bigint;
  v_count integer;
  v_app_role text;
begin
  if p_actor_user_id is null or p_restaurant_id is null or p_device_id is null then
    raise exception 'Actor, restaurant and device are required' using errcode = '22023';
  end if;
  if p_after_sequence_id is null or p_after_sequence_id < 0 then
    raise exception 'Cursor must be a non-negative sequence ID' using errcode = '22023';
  end if;
  if p_limit is null or p_limit < 1 or p_limit > 200 then
    raise exception 'Page size must be between 1 and 200' using errcode = '22023';
  end if;

  if not exists (
    select 1
      from public.restaurant_memberships m
      join public.restaurants r on r.id = m.restaurant_id
     where m.restaurant_id = p_restaurant_id
       and m.user_id = p_actor_user_id
       and m.status = 'active'
       and r.status = 'active'
  ) then
    raise exception 'Active restaurant membership required' using errcode = '42501';
  end if;

  select d.app_role into v_app_role
    from public.pos_devices d
   where d.id = p_device_id
     and d.restaurant_id = p_restaurant_id
     and d.status = 'active';
  if not found then
    raise exception 'Active POS device required' using errcode = '42501';
  end if;
  if not public.restaurant_has_app_entitlement(p_restaurant_id, v_app_role) then
    raise exception 'An active subscription with this POS app entitlement is required' using errcode = '42501';
  end if;

  with page as (
    select c.sequence_id, c.id, c.source_device_id, c.entity_type, c.entity_id,
           c.operation, c.schema_version, c.payload, c.created_at
      from public.cloud_change_events c
     where c.restaurant_id = p_restaurant_id
       and c.sequence_id > p_after_sequence_id
     order by c.sequence_id
     limit p_limit
  )
  select coalesce(jsonb_agg(to_jsonb(page) order by page.sequence_id), '[]'::jsonb),
         max(page.sequence_id),
         count(*)::integer
    into v_changes, v_next_cursor, v_count
    from page;

  update public.pos_devices
     set last_seen_at = now(), updated_at = now()
   where id = p_device_id and restaurant_id = p_restaurant_id;

  return jsonb_build_object(
    'changes', v_changes,
    'next_cursor', coalesce(v_next_cursor, p_after_sequence_id),
    'has_more', v_count = p_limit,
    'count', v_count
  );
end;
$$;

revoke all on function public.ingest_sync_operation(uuid, uuid, uuid, text, text, text, text, integer, jsonb) from public, anon, authenticated;
grant execute on function public.ingest_sync_operation(uuid, uuid, uuid, text, text, text, text, integer, jsonb) to service_role;
revoke all on function public.read_cloud_changes(uuid, uuid, uuid, bigint, integer) from public, anon, authenticated;
grant execute on function public.read_cloud_changes(uuid, uuid, uuid, bigint, integer) to service_role;

commit;
