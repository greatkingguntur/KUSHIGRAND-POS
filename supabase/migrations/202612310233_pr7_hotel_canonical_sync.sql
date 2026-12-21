-- PR7: accept hotel entity snapshots through the same trusted canonical
-- write path used by restaurant entities. The table/type mapping is explicit;
-- tenant ownership is checked before every insert/update/delete.
begin;

alter function public.apply_sync_canonical_entity(uuid,uuid,text,text,text,jsonb)
  rename to apply_sync_canonical_entity_pre_hotel;

create or replace function public.apply_sync_canonical_entity(
  p_actor_user_id uuid,
  p_restaurant_id uuid,
  p_entity_type text,
  p_entity_id text,
  p_operation text,
  p_payload jsonb
) returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_role text;
  v_table text;
  v_tenant_column text;
  v_hotel_id uuid;
  v_id uuid;
  v_columns text;
  v_selects text;
  v_updates text;
  v_has_active boolean;
  v_existing_tenant uuid;
begin
  if p_entity_type not like 'hotel\_%' then
    perform public.apply_sync_canonical_entity_pre_hotel(
      p_actor_user_id,p_restaurant_id,p_entity_type,p_entity_id,p_operation,p_payload
    );
    return;
  end if;

  if p_actor_user_id is null or p_restaurant_id is null
     or p_entity_id is null or p_payload is null
     or jsonb_typeof(p_payload) <> 'object' then
    raise exception 'Invalid hotel sync identity or payload' using errcode='22023';
  end if;
  if p_operation not in ('upsert','delete') then
    raise exception 'Unsupported hotel sync operation' using errcode='22023';
  end if;
  if p_payload ? 'id' and p_payload->>'id' <> p_entity_id then
    raise exception 'Hotel payload ID does not match operation identity' using errcode='22023';
  end if;
  begin
    v_id := p_entity_id::uuid;
  exception when invalid_text_representation then
    raise exception 'Hotel entity ID must be a UUID' using errcode='22023';
  end;

  select m.role into v_role
    from public.restaurant_memberships m
    join public.restaurants r on r.id=m.restaurant_id
   where m.restaurant_id=p_restaurant_id and m.user_id=p_actor_user_id
     and m.status='active' and r.status='active';
  if not found then
    raise exception 'Active restaurant membership required' using errcode='42501';
  end if;
  if lower(v_role) not in ('owner','manager') then
    raise exception 'Only owners and managers can synchronize hotel operations' using errcode='42501';
  end if;

  v_table := case p_entity_type
    when 'hotel_property' then 'hotel_properties'
    when 'hotel_building' then 'hotel_buildings'
    when 'hotel_floor' then 'hotel_floors'
    when 'hotel_room_type' then 'hotel_room_types'
    when 'hotel_room' then 'hotel_rooms'
    when 'hotel_guest' then 'hotel_guests'
    when 'hotel_reservation' then 'hotel_reservations'
    when 'hotel_room_allocation' then 'hotel_reservation_room_allocations'
    when 'hotel_housekeeping_task' then 'hotel_housekeeping_tasks'
    when 'hotel_maintenance_request' then 'hotel_maintenance_requests'
    when 'hotel_maintenance_work_order' then 'hotel_maintenance_work_orders'
    when 'hotel_guest_folio' then 'hotel_guest_folios'
    when 'hotel_folio_charge' then 'hotel_guest_folio_charges'
    when 'hotel_folio_payment' then 'hotel_guest_folio_payments'
    else null end;
  if v_table is null or to_regclass(format('public.%I',v_table)) is null then
    raise exception 'Unsupported or unavailable hotel entity type: %',p_entity_type using errcode='22023';
  end if;

  if p_entity_type='hotel_property' then
    v_tenant_column := 'restaurant_id';
    if nullif(p_payload->>'restaurant_id','')::uuid is distinct from p_restaurant_id then
      raise exception 'Hotel property belongs to a different restaurant' using errcode='42501';
    end if;
    v_hotel_id := v_id;
  else
    v_tenant_column := 'hotel_id';
    begin
      v_hotel_id := (p_payload->>'hotel_id')::uuid;
    exception when invalid_text_representation or null_value_not_allowed then
      raise exception 'Hotel entity requires a valid hotel_id' using errcode='22023';
    end;
    if not exists(select 1 from public.hotel_properties hp
      where hp.id=v_hotel_id and hp.restaurant_id=p_restaurant_id) then
      raise exception 'Hotel entity belongs to a different restaurant' using errcode='42501';
    end if;
  end if;

  -- Reject attempts to move an existing entity across tenant boundaries.
  execute format('select %I from public.%I where id=$1',v_tenant_column,v_table)
    into v_existing_tenant using v_id;
  if found and v_existing_tenant is distinct from
      (case when v_tenant_column='restaurant_id' then p_restaurant_id else v_hotel_id end) then
    raise exception 'Existing hotel entity belongs to a different tenant' using errcode='42501';
  end if;

  if p_operation='delete' then
    -- Hotel financial/history records must use their business lifecycle APIs.
    select exists(select 1 from pg_attribute
      where attrelid=to_regclass(format('public.%I',v_table))
        and attname='is_active' and not attisdropped) into v_has_active;
    if not v_has_active then
      raise exception 'Hotel entity deletion is not supported; use its lifecycle action' using errcode='22023';
    end if;
    execute format('update public.%I set is_active=false where id=$1 and %I=$2',
      v_table,v_tenant_column)
      using v_id,case when v_tenant_column='restaurant_id' then p_restaurant_id else v_hotel_id end;
    if not found then raise exception 'Hotel entity not found in this tenant' using errcode='P0002'; end if;
    return;
  end if;

  -- Only real table columns supplied by the snapshot are written. The table
  -- name comes from the allowlist above; column names come from pg_catalog.
  select
    string_agg(format('%I',a.attname),',' order by a.attnum),
    string_agg(format('(jsonb_populate_record(null::public.%I,$1)).%I',v_table,a.attname),',' order by a.attnum),
    string_agg(format('%I=excluded.%I',a.attname,a.attname),',' order by a.attnum)
  into v_columns,v_selects,v_updates
  from pg_attribute a
  where a.attrelid=to_regclass(format('public.%I',v_table))
    and a.attnum>0 and not a.attisdropped and a.attgenerated=''
    and p_payload ? a.attname;

  if v_columns is null or not (p_payload ? 'id') then
    raise exception 'Hotel snapshot has no writable identity columns' using errcode='22023';
  end if;
  v_updates := nullif(v_updates,'');
  if v_updates is null then
    execute format('insert into public.%I (%s) select %s from (select $1::jsonb as payload) s on conflict (id) do nothing',
      v_table,v_columns,
      (select string_agg(format('(jsonb_populate_record(null::public.%I,payload)).%I',v_table,a.attname),',' order by a.attnum)
       from pg_attribute a where a.attrelid=to_regclass(format('public.%I',v_table))
       and a.attnum>0 and not a.attisdropped and a.attgenerated='' and p_payload ? a.attname))
      using p_payload;
  else
    execute format(
      'insert into public.%I (%s) select %s from (select $1::jsonb as payload) s on conflict (id) do update set %s',
      v_table,v_columns,
      (select string_agg(format('(jsonb_populate_record(null::public.%I,payload)).%I',v_table,a.attname),',' order by a.attnum)
       from pg_attribute a where a.attrelid=to_regclass(format('public.%I',v_table))
       and a.attnum>0 and not a.attisdropped and a.attgenerated='' and p_payload ? a.attname),
      v_updates)
      using p_payload;
  end if;
end;
$$;

revoke all on function public.apply_sync_canonical_entity(uuid,uuid,text,text,text,jsonb)
  from public,anon,authenticated;
grant execute on function public.apply_sync_canonical_entity(uuid,uuid,text,text,text,jsonb)
  to service_role;

commit;
