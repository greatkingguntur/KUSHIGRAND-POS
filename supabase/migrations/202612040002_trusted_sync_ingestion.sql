-- Trusted sync ingestion primitives. Clients cannot call ingest directly.
begin;

create or replace function public.activate_pos_device(
  p_restaurant_id uuid,
  p_device_id uuid
)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_updated integer;
begin
  if (select auth.uid()) is null then
    raise exception 'Authentication required' using errcode = '28000';
  end if;
  if not public.has_restaurant_role(p_restaurant_id, array['owner', 'manager']) then
    raise exception 'Only an active owner or manager can activate POS devices' using errcode = '42501';
  end if;

  update public.pos_devices
     set status = 'active', updated_at = now()
   where restaurant_id = p_restaurant_id
     and id = p_device_id
     and status = 'pending';
  get diagnostics v_updated = row_count;

  if v_updated = 1 then
    insert into public.audit_events(restaurant_id, actor_user_id, device_id, action, entity_type, entity_id)
    values (p_restaurant_id, (select auth.uid()), p_device_id,
            'pos_device_activated', 'pos_device', p_device_id::text);
  end if;
  return v_updated = 1;
end;
$$;

revoke all on function public.activate_pos_device(uuid, uuid) from public;
grant execute on function public.activate_pos_device(uuid, uuid) to authenticated;

-- Called only by the trusted Edge Function using the server-side service role.
-- Receipt and change-feed writes commit atomically in this transaction.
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
  if not exists (
    select 1 from public.pos_devices d
     where d.id = p_device_id
       and d.restaurant_id = p_restaurant_id
       and d.status = 'active'
  ) then
    raise exception 'Active POS device required' using errcode = '42501';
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
    restaurant_id, entity_type, entity_id, operation, schema_version, payload
  ) values (
    p_restaurant_id, p_entity_type, p_entity_id, p_operation, p_schema_version, p_payload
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

revoke all on function public.ingest_sync_operation(uuid, uuid, uuid, text, text, text, text, integer, jsonb) from public, anon, authenticated;
grant execute on function public.ingest_sync_operation(uuid, uuid, uuid, text, text, text, text, integer, jsonb) to service_role;

commit;
