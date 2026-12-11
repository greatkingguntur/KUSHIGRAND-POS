-- PR2: Apply a deliberately small, explicit set of canonical entities
-- inside the same transaction as the receipt and durable change-feed event.
begin;

create or replace function public.apply_sync_canonical_entity(
  p_actor_user_id uuid,
  p_restaurant_id uuid,
  p_entity_type text,
  p_entity_id text,
  p_operation text,
  p_payload jsonb
)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_role text;
  v_id uuid;
  v_name text;
  v_category_id uuid;
  v_price integer;
  v_capacity integer;
  v_sort_order integer;
  v_is_active boolean;
  v_is_available boolean;
  v_status text;
begin
  if p_actor_user_id is null or p_restaurant_id is null
     or p_entity_id is null or p_payload is null
     or jsonb_typeof(p_payload) <> 'object' then
    raise exception 'Invalid canonical sync identity or payload' using errcode = '22023';
  end if;

  select m.role into v_role
    from public.restaurant_memberships m
    join public.restaurants r on r.id = m.restaurant_id
   where m.restaurant_id = p_restaurant_id
     and m.user_id = p_actor_user_id
     and m.status = 'active'
     and r.status = 'active';
  if not found then
    raise exception 'Active restaurant membership required' using errcode = '42501';
  end if;

  if p_operation not in ('upsert', 'delete') then
    raise exception 'Unsupported canonical operation' using errcode = '22023';
  end if;

  if p_payload ? 'id' and p_payload->>'id' <> p_entity_id then
    raise exception 'Payload entity ID does not match operation identity' using errcode = '22023';
  end if;

  begin
    v_id := p_entity_id::uuid;
  exception when invalid_text_representation then
    raise exception 'Canonical entity ID must be a UUID' using errcode = '22023';
  end;

  if p_entity_type in ('menu_category', 'menu_item', 'dining_table') then
    if v_role not in ('owner', 'manager') then
      raise exception 'Only owners and managers can synchronize catalogue and table setup' using errcode = '42501';
    end if;
  else
    raise exception 'Unsupported canonical entity type: %', p_entity_type using errcode = '22023';
  end if;

  if p_operation = 'delete' then
    case p_entity_type
      when 'menu_category' then
        update public.menu_categories
           set is_active = false, updated_at = now()
         where restaurant_id = p_restaurant_id and id = v_id;
      when 'menu_item' then
        update public.menu_items
           set is_available = false, updated_at = now()
         where restaurant_id = p_restaurant_id and id = v_id;
      when 'dining_table' then
        update public.dining_tables
           set status = 'inactive', updated_at = now()
         where restaurant_id = p_restaurant_id and id = v_id;
    end case;
    if not found then
      raise exception 'Canonical entity does not exist in this restaurant' using errcode = 'P0002';
    end if;
    return;
  end if;

  if p_entity_type = 'menu_category' then
    v_name := nullif(trim(p_payload->>'name'), '');
    if v_name is null or char_length(v_name) > 80 then
      raise exception 'Menu category name is required (max 80 characters)' using errcode = '22023';
    end if;
    v_sort_order := coalesce((p_payload->>'sort_order')::integer, 0);
    v_is_active := coalesce((p_payload->>'is_active')::boolean, true);
    insert into public.menu_categories(id, restaurant_id, name, sort_order, is_active, updated_at)
    values (v_id, p_restaurant_id, v_name, v_sort_order, v_is_active, now())
    on conflict (restaurant_id, id) do update
      set name = excluded.name, sort_order = excluded.sort_order,
          is_active = excluded.is_active, updated_at = now();
  elsif p_entity_type = 'menu_item' then
    v_name := nullif(trim(p_payload->>'name'), '');
    if v_name is null or char_length(v_name) > 120 then
      raise exception 'Menu item name is required (max 120 characters)' using errcode = '22023';
    end if;
    if coalesce(p_payload->>'price_paise', '') !~ '^[0-9]{1,9}$' then
      raise exception 'Menu item price_paise must be a non-negative integer' using errcode = '22023';
    end if;
    v_price := (p_payload->>'price_paise')::integer;
    v_category_id := nullif(p_payload->>'category_id', '')::uuid;
    v_sort_order := coalesce((p_payload->>'sort_order')::integer, 0);
    v_is_available := coalesce((p_payload->>'is_available')::boolean, true);
    insert into public.menu_items(
      id, restaurant_id, category_id, name, description, price_paise,
      sku, image_url, is_available, sort_order, updated_at
    ) values (
      v_id, p_restaurant_id, v_category_id, v_name,
      coalesce(p_payload->>'description', ''), v_price,
      nullif(trim(p_payload->>'sku'), ''), nullif(trim(p_payload->>'image_url'), ''),
      v_is_available, v_sort_order, now()
    )
    on conflict (restaurant_id, id) do update
      set category_id = excluded.category_id, name = excluded.name,
          description = excluded.description, price_paise = excluded.price_paise,
          sku = excluded.sku, image_url = excluded.image_url,
          is_available = excluded.is_available, sort_order = excluded.sort_order,
          updated_at = now();
  elsif p_entity_type = 'dining_table' then
    v_name := nullif(trim(p_payload->>'name'), '');
    if v_name is null or char_length(v_name) > 40 then
      raise exception 'Dining table name is required (max 40 characters)' using errcode = '22023';
    end if;
    if coalesce(p_payload->>'capacity', '') !~ '^[0-9]{1,3}$' then
      raise exception 'Dining table capacity must be an integer' using errcode = '22023';
    end if;
    v_capacity := (p_payload->>'capacity')::integer;
    if v_capacity < 1 or v_capacity > 100 then
      raise exception 'Dining table capacity is outside the supported range' using errcode = '22023';
    end if;
    v_sort_order := coalesce((p_payload->>'sort_order')::integer, 0);
    v_status := coalesce(p_payload->>'status', 'available');
    if v_status not in ('available','occupied','reserved','inactive') then
      raise exception 'Invalid dining table status' using errcode = '22023';
    end if;
    insert into public.dining_tables(
      id, restaurant_id, name, section, capacity, status, sort_order, updated_at
    ) values (
      v_id, p_restaurant_id, v_name,
      coalesce(nullif(trim(p_payload->>'section'), ''), 'Main'),
      v_capacity, v_status, v_sort_order, now()
    )
    on conflict (restaurant_id, id) do update
      set name = excluded.name, section = excluded.section,
          capacity = excluded.capacity, status = excluded.status,
          sort_order = excluded.sort_order, updated_at = now();
  end if;
end;
$$;

revoke all on function public.apply_sync_canonical_entity(uuid,uuid,text,text,text,jsonb)
  from public, anon, authenticated;
grant execute on function public.apply_sync_canonical_entity(uuid,uuid,text,text,text,jsonb)
  to service_role;

-- Replace ingestion so canonical mutation, idempotency receipt and feed event
-- share one PostgreSQL transaction. A handler failure rolls back all three.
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
    select 1 from public.restaurant_memberships m
    join public.restaurants r on r.id = m.restaurant_id
    where m.restaurant_id = p_restaurant_id and m.user_id = p_actor_user_id
      and m.status = 'active' and r.status = 'active'
  ) then
    raise exception 'Active restaurant membership required' using errcode = '42501';
  end if;
  select d.app_role into v_app_role from public.pos_devices d
   where d.id = p_device_id and d.restaurant_id = p_restaurant_id and d.status = 'active';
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
    select * into v_existing from public.sync_operation_receipts
     where restaurant_id = p_restaurant_id and device_id = p_device_id
       and idempotency_key = p_idempotency_key;
    if v_existing.payload <> p_payload or v_existing.entity_type <> p_entity_type
       or v_existing.entity_id <> p_entity_id or v_existing.operation <> p_operation
       or v_existing.schema_version <> p_schema_version then
      raise exception 'Idempotency key was already used for a different operation' using errcode = '22023';
    end if;
    return jsonb_build_object(
      'status', 'duplicate', 'receipt_id', v_existing.id,
      'change_id', v_existing.response -> 'change_id',
      'sequence_id', v_existing.response -> 'sequence_id'
    );
  end if;

  perform public.apply_sync_canonical_entity(
    p_actor_user_id, p_restaurant_id, p_entity_type, p_entity_id, p_operation, p_payload
  );

  insert into public.cloud_change_events(
    restaurant_id, source_device_id, entity_type, entity_id, operation, schema_version, payload
  ) values (
    p_restaurant_id, p_device_id, p_entity_type, p_entity_id, p_operation, p_schema_version, p_payload
  ) returning id, sequence_id into v_change_id, v_sequence_id;

  update public.sync_operation_receipts
     set response = jsonb_build_object('change_id', v_change_id, 'sequence_id', v_sequence_id)
   where id = v_receipt_id;
  update public.pos_devices set last_seen_at = now(), updated_at = now()
   where id = p_device_id and restaurant_id = p_restaurant_id;
  insert into public.audit_events(
    restaurant_id, actor_user_id, device_id, action, entity_type, entity_id
  ) values (
    p_restaurant_id, p_actor_user_id, p_device_id,
    'sync_operation_applied', p_entity_type, p_entity_id
  );
  return jsonb_build_object(
    'status', 'accepted', 'receipt_id', v_receipt_id,
    'change_id', v_change_id, 'sequence_id', v_sequence_id
  );
end;
$$;

revoke all on function public.ingest_sync_operation(uuid,uuid,uuid,text,text,text,text,integer,jsonb)
  from public, anon, authenticated;
grant execute on function public.ingest_sync_operation(uuid,uuid,uuid,text,text,text,text,integer,jsonb)
  to service_role;

commit;
