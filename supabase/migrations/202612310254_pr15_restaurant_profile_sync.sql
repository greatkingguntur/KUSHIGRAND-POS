-- PR15: shared tenant-bound restaurant profile synchronization.
begin;
alter table public.web_pos_restaurant_profiles
  add column if not exists currency_code text not null default 'INR' check(currency_code ~ '^[A-Z]{3}$'),
  add column if not exists gst_supply_type text not null default 'intra_state' check(gst_supply_type in ('intra_state','inter_state')),
  add column if not exists enabled_order_types jsonb not null default '["dine_in","pickup","delivery"]'::jsonb check(jsonb_typeof(enabled_order_types)='array'),
  add column if not exists enabled_modules jsonb not null default '["billing","menu","orders","kitchen","tables","inventory","reports"]'::jsonb check(jsonb_typeof(enabled_modules)='array');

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
  v_profile_name text; v_profile_business_type text; v_profile_tax_mode text;
  v_profile_gst_treatment text; v_profile_gst_supply_type text; v_profile_currency text;
  v_profile_gstin text; v_profile_order_types jsonb; v_profile_modules jsonb;
begin
  if p_entity_type = 'restaurant_profile' then
    if p_actor_user_id is null or p_restaurant_id is null or p_entity_id is null or p_payload is null
       or jsonb_typeof(p_payload)<>'object' or p_operation is distinct from 'upsert' then
      raise exception 'Invalid restaurant profile sync operation' using errcode='22023';
    end if;
    if p_payload->>'id' is distinct from p_entity_id or coalesce(p_payload->>'restaurant_id',p_entity_id) is distinct from p_entity_id then
      raise exception 'Restaurant profile identity does not match its tenant' using errcode='22023';
    end if;
    begin v_id:=p_entity_id::uuid; exception when invalid_text_representation then
      raise exception 'Restaurant profile tenant ID must be a UUID' using errcode='22023'; end;
    if v_id is distinct from p_restaurant_id then raise exception 'Restaurant profile cannot be written across tenants' using errcode='42501'; end if;
    select m.role into v_role from public.restaurant_memberships m join public.restaurants r on r.id=m.restaurant_id
     where m.restaurant_id=p_restaurant_id and m.user_id=p_actor_user_id and m.status='active' and r.status='active';
    if not found or lower(v_role) not in ('owner','manager') then
      raise exception 'Only active restaurant owners and managers can update the profile' using errcode='42501'; end if;
    v_profile_name:=nullif(trim(coalesce(p_payload->>'display_name',p_payload->>'restaurant_name')),'');
    v_profile_business_type:=coalesce(p_payload->>'business_type','full_service');
    v_profile_tax_mode:=coalesce(p_payload->>'tax_mode','exclusive');
    v_profile_gst_treatment:=coalesce(p_payload->>'gst_treatment','not_registered');
    v_profile_gst_supply_type:=coalesce(p_payload->>'gst_supply_type','intra_state');
    v_profile_currency:=coalesce(p_payload->>'currency_code','INR');
    v_profile_gstin:=nullif(trim(p_payload->>'gstin'),'');
    v_profile_order_types:=coalesce(p_payload->'enabled_order_types','["dine_in","pickup","delivery"]'::jsonb);
    v_profile_modules:=coalesce(p_payload->'enabled_modules','["billing","menu","orders","kitchen","tables","inventory","reports"]'::jsonb);
    if v_profile_name is null or char_length(v_profile_name)>160
       or v_profile_business_type not in ('full_service','quick_service','cafe','bakery_sweets','cloud_kitchen','catering','other')
       or v_profile_tax_mode not in ('inclusive','exclusive')
       or v_profile_gst_treatment not in ('not_registered','restaurant_5','specified_premises_18','exempt')
       or v_profile_gst_supply_type not in ('intra_state','inter_state')
       or char_length(v_profile_currency)<>3 or v_profile_currency !~ '^[A-Z][A-Z][A-Z]'
       or jsonb_typeof(v_profile_order_types)<>'array' or jsonb_typeof(v_profile_modules)<>'array' then
      raise exception 'Restaurant profile fields or enabled features are invalid' using errcode='22023';
    end if;
    if jsonb_array_length(v_profile_order_types)<1 or jsonb_array_length(v_profile_modules)<1 then
      raise exception 'At least one order type and module must remain enabled' using errcode='22023';
    end if;
    if exists(select 1 from jsonb_array_elements_text(v_profile_order_types) e(value) where value not in ('dine_in','pickup','delivery'))
       or exists(select 1 from jsonb_array_elements_text(v_profile_modules) e(value) where value not in ('billing','menu','orders','kitchen','tables','inventory','reports')) then
      raise exception 'Restaurant profile contains an unsupported order type or module' using errcode='22023';
    end if;
    if not (v_profile_modules ? 'billing') or not (v_profile_modules ? 'orders') then
      raise exception 'Restaurant profile must keep billing and orders enabled' using errcode='22023';
    end if;
    if v_profile_gst_treatment in ('restaurant_5','specified_premises_18') and v_profile_gstin is null then
      raise exception 'GSTIN is required for the selected taxable GST treatment' using errcode='22023';
    end if;
    update public.restaurants set name=v_profile_name,updated_at=now() where id=p_restaurant_id;
    insert into public.web_pos_restaurant_profiles(restaurant_id,display_name,business_type,gstin,gst_treatment,tax_mode,currency_code,gst_supply_type,enabled_order_types,enabled_modules,phone,email,address,updated_by,updated_at)
    values(p_restaurant_id,v_profile_name,v_profile_business_type,v_profile_gstin,v_profile_gst_treatment,v_profile_tax_mode,v_profile_currency,v_profile_gst_supply_type,v_profile_order_types,v_profile_modules,nullif(trim(p_payload->>'phone'),''),nullif(trim(p_payload->>'email'),''),nullif(trim(p_payload->>'address'),''),p_actor_user_id,now())
    on conflict(restaurant_id) do update set display_name=excluded.display_name,business_type=excluded.business_type,gstin=excluded.gstin,gst_treatment=excluded.gst_treatment,tax_mode=excluded.tax_mode,currency_code=excluded.currency_code,gst_supply_type=excluded.gst_supply_type,enabled_order_types=excluded.enabled_order_types,enabled_modules=excluded.enabled_modules,phone=excluded.phone,email=excluded.email,address=excluded.address,updated_by=excluded.updated_by,updated_at=now();
    return;
  end if;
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
    when 'hotel_amenity' then 'hotel_amenities'
    when 'hotel_tariff' then 'hotel_tariffs'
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

       or jsonb_typeof(v_profile_order_types)<>'array' or jsonb_typeof(v_profile_modules)<>'array' then
      raise exception 'Restaurant profile fields or enabled features are invalid' using errcode='22023'; end if;
    if jsonb_array_length(v_profile_order_types)<1 or jsonb_array_length(v_profile_modules)<1 then
      raise exception 'At least one order type and module must remain enabled' using errcode='22023'; end if;
    if exists(select 1 from jsonb_array_elements_text(v_profile_order_types) e(value) where value not in ('dine_in','pickup','delivery'))
       or exists(select 1 from jsonb_array_elements_text(v_profile_modules) e(value) where value not in ('billing','menu','orders','kitchen','tables','inventory','reports')) then
      raise exception 'Restaurant profile contains an unsupported order type or module' using errcode='22023'; end if;
    if not (v_profile_modules ? 'billing') or not (v_profile_modules ? 'orders') then
      raise exception 'Restaurant profile must keep billing and orders enabled' using errcode='22023'; end if;
    if v_profile_gst_treatment in ('restaurant_5','specified_premises_18') and v_profile_gstin is null then
      raise exception 'GSTIN is required for the selected taxable GST treatment' using errcode='22023'; end if;
    update public.restaurants set name=v_profile_name,updated_at=now() where id=p_restaurant_id;
    insert into public.web_pos_restaurant_profiles(restaurant_id,display_name,business_type,gstin,gst_treatment,tax_mode,currency_code,gst_supply_type,enabled_order_types,enabled_modules,phone,email,address,updated_by,updated_at)
    values(p_restaurant_id,v_profile_name,v_profile_business_type,v_profile_gstin,v_profile_gst_treatment,v_profile_tax_mode,v_profile_currency,v_profile_gst_supply_type,v_profile_order_types,v_profile_modules,nullif(trim(p_payload->>'phone'),''),nullif(trim(p_payload->>'email'),''),nullif(trim(p_payload->>'address'),''),p_actor_user_id,now())
    on conflict(restaurant_id) do update set display_name=excluded.display_name,business_type=excluded.business_type,gstin=excluded.gstin,gst_treatment=excluded.gst_treatment,tax_mode=excluded.tax_mode,currency_code=excluded.currency_code,gst_supply_type=excluded.gst_supply_type,enabled_order_types=excluded.enabled_order_types,enabled_modules=excluded.enabled_modules,phone=excluded.phone,email=excluded.email,address=excluded.address,updated_by=excluded.updated_by,updated_at=now();
    return;
  end if;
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
    when 'hotel_amenity' then 'hotel_amenities'
    when 'hotel_tariff' then 'hotel_tariffs'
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

create or replace function public.emit_web_restaurant_profile_change()
returns trigger language plpgsql security definer set search_path=''
as $$
declare v_device_id uuid; v_payload jsonb;
begin
 if coalesce(current_setting('app.sync_ingestion',true),'false')='true' or auth.uid() is null then return new; end if;
 update public.restaurants set name=new.display_name,updated_at=now() where id=new.restaurant_id;
 v_device_id:=public.ensure_web_sync_device(new.restaurant_id,auth.uid());
 v_payload:=to_jsonb(new)||jsonb_build_object('id',new.restaurant_id::text,'restaurant_id',new.restaurant_id::text);
 insert into public.cloud_change_events(restaurant_id,source_device_id,entity_type,entity_id,operation,schema_version,payload)
 values(new.restaurant_id,v_device_id,'restaurant_profile',new.restaurant_id::text,'upsert',1,v_payload);
 return new;
end;
$$;
revoke all on function public.emit_web_restaurant_profile_change() from public,anon,authenticated;
drop trigger if exists web_sync_restaurant_profile on public.web_pos_restaurant_profiles;
create trigger web_sync_restaurant_profile after insert or update on public.web_pos_restaurant_profiles
 for each row execute function public.emit_web_restaurant_profile_change();

create or replace function public.prevent_restaurant_profile_delete()
returns trigger language plpgsql security definer set search_path=''
as $$
begin
 raise exception 'Restaurant profiles cannot be deleted; use the owner business-archive workflow' using errcode='55000';
end;
$$;
revoke all on function public.prevent_restaurant_profile_delete() from public,anon,authenticated;
drop trigger if exists web_prevent_restaurant_profile_delete on public.web_pos_restaurant_profiles;
create trigger web_prevent_restaurant_profile_delete before delete on public.web_pos_restaurant_profiles
 for each row execute function public.prevent_restaurant_profile_delete();
notify pgrst,'reload schema';
commit;
