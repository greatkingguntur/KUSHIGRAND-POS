-- Phase 4: canonical Android/Web synchronization for ingredients and recipes.
-- Preserve the existing canonical state machines by delegating all other
-- entities to the previously installed implementation.
begin;

alter function public.apply_sync_canonical_entity(uuid,uuid,text,text,text,jsonb)
  rename to apply_sync_canonical_entity_pre_phase4;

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
  v_id uuid;
  v_menu_item_id uuid;
  v_component jsonb;
  v_ingredient_id uuid;
  v_quantity bigint;
  v_created timestamptz;
  v_updated timestamptz;
  v_stock bigint;
  v_threshold bigint;
  v_name text;
  v_unit text;
  v_active boolean;
  v_key text;
  v_delta bigint;
  v_after bigint;
  v_reason text;
  v_movement_type text;
  v_ingredient public.ingredients%rowtype;
begin
  if p_entity_type not in ('ingredient','recipe_component','ingredient_movement') then
    perform public.apply_sync_canonical_entity_pre_phase4(
      p_actor_user_id,p_restaurant_id,p_entity_type,p_entity_id,p_operation,p_payload
    );
    return;
  end if;

  if p_actor_user_id is null or p_restaurant_id is null or
     p_entity_id is null or p_payload is null or jsonb_typeof(p_payload)<>'object' then
    raise exception 'Invalid inventory sync identity or payload' using errcode='22023';
  end if;
  select m.role into v_role
    from public.restaurant_memberships m
    join public.restaurants r on r.id=m.restaurant_id
   where m.restaurant_id=p_restaurant_id and m.user_id=p_actor_user_id
     and m.status='active' and r.status='active';
  if not found then
    raise exception 'Active restaurant membership required' using errcode='42501';
  end if;
  if v_role not in ('owner','manager') then
    raise exception 'Only owners and managers can synchronize ingredients and recipes' using errcode='42501';
  end if;
  if p_operation not in ('upsert','delete') then
    raise exception 'Unsupported inventory sync operation' using errcode='22023';
  end if;
  if p_payload ? 'id' and p_payload->>'id'<>p_entity_id then
    raise exception 'Inventory payload ID does not match operation identity' using errcode='22023';
  end if;
  begin
    v_id:=p_entity_id::uuid;
  exception when invalid_text_representation then
    raise exception 'Inventory entity ID must be a UUID' using errcode='22023';
  end;

  if p_entity_type='ingredient_movement' then
    if p_operation<>'upsert' then
      raise exception 'Ingredient movements cannot be deleted' using errcode='22023';
    end if;
    v_key:=p_payload->>'idempotency_key';
    v_movement_type:=p_payload->>'movement_type';
    v_reason:=nullif(trim(p_payload->>'reason'),'');
    if v_key is null or char_length(v_key) not between 8 and 160 or
       v_key<>p_entity_id or v_movement_type not in ('restock','adjustment') or
       coalesce(p_payload->>'quantity_delta_milli','') !~ '^-?[0-9]{1,12}
      update public.ingredients set is_active=false,updated_at=now()
       where restaurant_id=p_restaurant_id and id=v_id;
      if not found then raise exception 'Ingredient not found' using errcode='P0002'; end if;
      return;
    end if;
    v_name:=nullif(trim(p_payload->>'name'),'');
    v_unit:=p_payload->>'unit_code';
    if v_name is null or char_length(v_name)>120 or v_unit not in ('g','ml','each')
      or coalesce(p_payload->>'stock_quantity_milli','') !~ '^[0-9]{1,12}$'
      or coalesce(p_payload->>'low_stock_threshold_milli','') !~ '^[0-9]{1,12}$' then
      raise exception 'Invalid ingredient snapshot' using errcode='22023';
    end if;
    v_stock:=(p_payload->>'stock_quantity_milli')::bigint;
    v_threshold:=(p_payload->>'low_stock_threshold_milli')::bigint;
    v_active:=coalesce((p_payload->>'is_active')::boolean,true);
    v_created:=to_timestamp(coalesce((p_payload->>'created_at_utc_ms')::numeric,extract(epoch from now())*1000)/1000);
    v_updated:=to_timestamp(coalesce((p_payload->>'updated_at_utc_ms')::numeric,extract(epoch from now())*1000)/1000);
    insert into public.ingredients(
      id,restaurant_id,name,unit_code,stock_quantity_milli,low_stock_threshold_milli,
      is_active,created_by,created_at,updated_at
    ) values (
      v_id,p_restaurant_id,v_name,v_unit,v_stock,v_threshold,v_active,p_actor_user_id,v_created,v_updated
    )
    on conflict(restaurant_id,id) do update set
      name=excluded.name,unit_code=excluded.unit_code,
      low_stock_threshold_milli=excluded.low_stock_threshold_milli,
      is_active=excluded.is_active,
      updated_at=greatest(public.ingredients.updated_at,excluded.updated_at);
    return;
  end if;

  v_menu_item_id:=v_id;
  if not exists(select 1 from public.menu_items
    where restaurant_id=p_restaurant_id and id=v_menu_item_id) then
    raise exception 'Recipe menu item not found' using errcode='P0002';
  end if;
  if p_operation='delete' then
    delete from public.recipe_components
     where restaurant_id=p_restaurant_id and menu_item_id=v_menu_item_id;
    return;
  end if;
  if jsonb_typeof(p_payload->'components')<>'array' or
     jsonb_array_length(p_payload->'components')>500 then
    raise exception 'Recipe components must be an array of at most 500 items' using errcode='22023';
  end if;
  delete from public.recipe_components
   where restaurant_id=p_restaurant_id and menu_item_id=v_menu_item_id;
  for v_component in select value from jsonb_array_elements(p_payload->'components') loop
    begin
      v_ingredient_id:=(v_component->>'ingredient_id')::uuid;
    exception when invalid_text_representation then
      raise exception 'Recipe ingredient ID must be a UUID' using errcode='22023';
    end;
    if coalesce(v_component->>'quantity_per_menu_unit_milli','') !~ '^[0-9]{1,10}$' then
      raise exception 'Recipe ingredient quantity must be a positive integer' using errcode='22023';
    end if;
    v_quantity:=(v_component->>'quantity_per_menu_unit_milli')::bigint;
    if v_quantity<=0 or not exists(select 1 from public.ingredients
      where restaurant_id=p_restaurant_id and id=v_ingredient_id and is_active) then
      raise exception 'Recipe ingredient is missing, inactive or has an invalid quantity' using errcode='23503';
    end if;
    insert into public.recipe_components(
      restaurant_id,menu_item_id,ingredient_id,quantity_per_menu_unit_milli
    ) values(p_restaurant_id,v_menu_item_id,v_ingredient_id,v_quantity);
  end loop;
end;
$$;

revoke all on function public.apply_sync_canonical_entity(uuid,uuid,text,text,text,jsonb)
  from public,anon,authenticated;
grant execute on function public.apply_sync_canonical_entity(uuid,uuid,text,text,text,jsonb)
  to service_role;

commit;
 or
       v_reason is null or char_length(v_reason)>500 then
      raise exception 'Invalid ingredient movement snapshot' using errcode='22023';
    end if;
    v_delta:=(p_payload->>'quantity_delta_milli')::bigint;
    if v_delta=0 or (v_movement_type='restock' and v_delta<0) or
       (v_movement_type='adjustment' and v_delta>0) then
      raise exception 'Ingredient movement direction is invalid' using errcode='22023';
    end if;
    begin
      v_ingredient_id:=(p_payload->>'ingredient_id')::uuid;
    exception when invalid_text_representation then
      raise exception 'Ingredient movement ID must be a UUID' using errcode='22023';
    end;
    if exists(select 1 from public.ingredient_movements
      where restaurant_id=p_restaurant_id and idempotency_key=v_key) then
      if not exists(select 1 from public.ingredient_movements
        where restaurant_id=p_restaurant_id and idempotency_key=v_key
          and ingredient_id=v_ingredient_id and movement_type=v_movement_type
          and quantity_delta_milli=v_delta and reason=v_reason) then
        raise exception 'Ingredient movement idempotency key conflicts with a different movement' using errcode='23505';
      end if;
      return;
    end if;
    select * into v_ingredient from public.ingredients
      where restaurant_id=p_restaurant_id and id=v_ingredient_id and is_active for update;
    if not found then raise exception 'Ingredient is missing or inactive' using errcode='P0002'; end if;
    v_after:=v_ingredient.stock_quantity_milli+v_delta;
    if v_after<0 then raise exception 'Ingredient movement would make stock negative' using errcode='23514'; end if;
    update public.ingredients set stock_quantity_milli=v_after,updated_at=now()
      where restaurant_id=p_restaurant_id and id=v_ingredient_id;
    insert into public.ingredient_movements(
      id,restaurant_id,ingredient_id,movement_type,quantity_delta_milli,stock_after_milli,
      idempotency_key,reason,actor_user_id,created_at
    ) values(
      md5(p_restaurant_id::text||':'||v_key)::uuid,p_restaurant_id,v_ingredient_id,
      v_movement_type,v_delta,v_after,v_key,v_reason,p_actor_user_id,
      to_timestamp(coalesce((p_payload->>'created_at_utc_ms')::numeric,extract(epoch from now())*1000)/1000)
    );
    return;
  end if;

  if p_entity_type='ingredient' then
    if p_operation='delete' then
      update public.ingredients set is_active=false,updated_at=now()
       where restaurant_id=p_restaurant_id and id=v_id;
      if not found then raise exception 'Ingredient not found' using errcode='P0002'; end if;
      return;
    end if;
    v_name:=nullif(trim(p_payload->>'name'),'');
    v_unit:=p_payload->>'unit_code';
    if v_name is null or char_length(v_name)>120 or v_unit not in ('g','ml','each')
      or coalesce(p_payload->>'stock_quantity_milli','') !~ '^[0-9]{1,12}$'
      or coalesce(p_payload->>'low_stock_threshold_milli','') !~ '^[0-9]{1,12}$' then
      raise exception 'Invalid ingredient snapshot' using errcode='22023';
    end if;
    v_stock:=(p_payload->>'stock_quantity_milli')::bigint;
    v_threshold:=(p_payload->>'low_stock_threshold_milli')::bigint;
    v_active:=coalesce((p_payload->>'is_active')::boolean,true);
    v_created:=to_timestamp(coalesce((p_payload->>'created_at_utc_ms')::numeric,extract(epoch from now())*1000)/1000);
    v_updated:=to_timestamp(coalesce((p_payload->>'updated_at_utc_ms')::numeric,extract(epoch from now())*1000)/1000);
    insert into public.ingredients(
      id,restaurant_id,name,unit_code,stock_quantity_milli,low_stock_threshold_milli,
      is_active,created_by,created_at,updated_at
    ) values (
      v_id,p_restaurant_id,v_name,v_unit,v_stock,v_threshold,v_active,p_actor_user_id,v_created,v_updated
    )
    on conflict(restaurant_id,id) do update set
      name=excluded.name,unit_code=excluded.unit_code,
      low_stock_threshold_milli=excluded.low_stock_threshold_milli,
      is_active=excluded.is_active,
      updated_at=greatest(public.ingredients.updated_at,excluded.updated_at);
    return;
  end if;

  v_menu_item_id:=v_id;
  if not exists(select 1 from public.menu_items
    where restaurant_id=p_restaurant_id and id=v_menu_item_id) then
    raise exception 'Recipe menu item not found' using errcode='P0002';
  end if;
  if p_operation='delete' then
    delete from public.recipe_components
     where restaurant_id=p_restaurant_id and menu_item_id=v_menu_item_id;
    return;
  end if;
  if jsonb_typeof(p_payload->'components')<>'array' or
     jsonb_array_length(p_payload->'components')>500 then
    raise exception 'Recipe components must be an array of at most 500 items' using errcode='22023';
  end if;
  delete from public.recipe_components
   where restaurant_id=p_restaurant_id and menu_item_id=v_menu_item_id;
  for v_component in select value from jsonb_array_elements(p_payload->'components') loop
    begin
      v_ingredient_id:=(v_component->>'ingredient_id')::uuid;
    exception when invalid_text_representation then
      raise exception 'Recipe ingredient ID must be a UUID' using errcode='22023';
    end;
    if coalesce(v_component->>'quantity_per_menu_unit_milli','') !~ '^[0-9]{1,10}$' then
      raise exception 'Recipe ingredient quantity must be a positive integer' using errcode='22023';
    end if;
    v_quantity:=(v_component->>'quantity_per_menu_unit_milli')::bigint;
    if v_quantity<=0 or not exists(select 1 from public.ingredients
      where restaurant_id=p_restaurant_id and id=v_ingredient_id and is_active) then
      raise exception 'Recipe ingredient is missing, inactive or has an invalid quantity' using errcode='23503';
    end if;
    insert into public.recipe_components(
      restaurant_id,menu_item_id,ingredient_id,quantity_per_menu_unit_milli
    ) values(p_restaurant_id,v_menu_item_id,v_ingredient_id,v_quantity);
  end loop;
end;
$$;

revoke all on function public.apply_sync_canonical_entity(uuid,uuid,text,text,text,jsonb)
  from public,anon,authenticated;
grant execute on function public.apply_sync_canonical_entity(uuid,uuid,text,text,text,jsonb)
  to service_role;

commit;
