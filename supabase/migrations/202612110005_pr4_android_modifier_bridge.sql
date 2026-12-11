-- PR4 modifier compatibility bridge: Android's shared legacy groups map to
-- one Web option group per assigned menu item; source IDs remain reversible.
begin;

alter table public.menu_option_groups add column if not exists sync_source_id text;
alter table public.menu_item_options add column if not exists sync_source_id text;
create index if not exists menu_option_groups_restaurant_sync_source_idx
  on public.menu_option_groups(restaurant_id, sync_source_id) where sync_source_id is not null;
create index if not exists menu_item_options_restaurant_sync_source_idx
  on public.menu_item_options(restaurant_id, sync_source_id) where sync_source_id is not null;

create table if not exists public.android_menu_modifier_groups (
  restaurant_id uuid not null references public.restaurants(id) on delete restrict,
  source_group_id text not null,
  name text not null,
  modifier_type text not null check (modifier_type in ('variant','addon')),
  selection_min integer not null check (selection_min >= 0),
  selection_max integer not null check (selection_max between 1 and 20),
  is_active boolean not null default true,
  created_at_utc_ms bigint not null,
  updated_at_utc_ms bigint not null,
  primary key (restaurant_id, source_group_id)
);
create table if not exists public.android_menu_modifier_options (
  restaurant_id uuid not null,
  source_option_id text not null,
  source_group_id text not null,
  name text not null,
  price_delta_paise integer not null check (price_delta_paise between 0 and 100000000),
  is_available boolean not null default true,
  sort_order integer not null default 0,
  created_at_utc_ms bigint not null,
  updated_at_utc_ms bigint not null,
  primary key (restaurant_id, source_option_id)
);
create table if not exists public.android_menu_modifier_assignments (
  restaurant_id uuid not null references public.restaurants(id) on delete restrict,
  menu_sku text not null,
  source_group_id text not null,
  is_assigned boolean not null,
  sort_order integer not null default 0,
  updated_at timestamptz not null default now(),
  primary key (restaurant_id, menu_sku, source_group_id)
);


revoke all on table public.android_menu_modifier_groups,
  public.android_menu_modifier_options,
  public.android_menu_modifier_assignments
  from public, anon, authenticated;

create or replace function public.apply_android_menu_customization(
  p_actor_user_id uuid, p_restaurant_id uuid, p_entity_id text,
  p_operation text, p_payload jsonb
) returns void
language plpgsql security definer set search_path=''
as $bridge$
declare
  v_role text;
  v_kind text;
  v_group_id text;
  v_option_id text;
  v_sku text;
  v_item_id uuid;
  v_group_uuid uuid;
  v_option_uuid uuid;
  v_group public.android_menu_modifier_groups%rowtype;
  v_option public.android_menu_modifier_options%rowtype;
  v_now timestamptz := now();
begin
  select m.role into v_role
    from public.restaurant_memberships m
    join public.restaurants r on r.id=m.restaurant_id
   where m.restaurant_id=p_restaurant_id and m.user_id=p_actor_user_id
     and m.status='active' and r.status='active';
  if not found or v_role not in ('owner','manager') then
    raise exception 'Active owner or manager membership required for modifier synchronization' using errcode='42501';
  end if;
  if p_operation not in ('upsert','delete') then
    raise exception 'Unsupported modifier operation' using errcode='22023';
  end if;
  v_kind := p_payload->>'kind';

  if v_kind='group' then
    v_group_id := p_payload->>'id';
    if v_group_id is null or v_group_id<>p_entity_id
       or nullif(trim(p_payload->>'name'),'') is null
       or char_length(trim(p_payload->>'name'))>80
       or coalesce(p_payload->>'modifier_type','') not in ('variant','addon')
       or coalesce((p_payload->>'selection_min')::integer,-1)<0
       or coalesce((p_payload->>'selection_max')::integer,0) not between 1 and 20
       or (p_payload->>'selection_min')::integer>(p_payload->>'selection_max')::integer
       or (p_payload->>'modifier_type'='variant' and (p_payload->>'selection_max')::integer<>1) then
      raise exception 'Invalid Android modifier group payload' using errcode='22023';
    end if;
    insert into public.android_menu_modifier_groups(
      restaurant_id,source_group_id,name,modifier_type,selection_min,selection_max,
      is_active,created_at_utc_ms,updated_at_utc_ms
    ) values (
      p_restaurant_id,v_group_id,trim(p_payload->>'name'),p_payload->>'modifier_type',
      (p_payload->>'selection_min')::integer,(p_payload->>'selection_max')::integer,
      coalesce((p_payload->>'is_active')::integer,1)=1,
      coalesce((p_payload->>'created_at_utc_ms')::bigint,(extract(epoch from v_now)*1000)::bigint),
      coalesce((p_payload->>'updated_at_utc_ms')::bigint,(extract(epoch from v_now)*1000)::bigint)
    ) on conflict (restaurant_id,source_group_id) do update set
      name=excluded.name,modifier_type=excluded.modifier_type,
      selection_min=excluded.selection_min,selection_max=excluded.selection_max,
      is_active=excluded.is_active,updated_at_utc_ms=excluded.updated_at_utc_ms;
    if p_operation='delete' then
      update public.android_menu_modifier_groups set is_active=false
       where restaurant_id=p_restaurant_id and source_group_id=v_group_id;
    end if;
    update public.menu_option_groups g set
      name=trim(p_payload->>'name'), option_type=p_payload->>'modifier_type',
      selection_mode=case when (p_payload->>'selection_max')::integer=1 then 'single' else 'multiple' end,
      is_required=(p_payload->>'selection_min')::integer>0,
      min_selections=(p_payload->>'selection_min')::integer,
      max_selections=(p_payload->>'selection_max')::integer,
      is_active=p_operation<>'delete' and coalesce((p_payload->>'is_active')::integer,1)=1,
      updated_at=v_now
     where g.restaurant_id=p_restaurant_id and g.sync_source_id=v_group_id
       and exists(select 1 from public.android_menu_modifier_assignments a
         join public.menu_items i on i.restaurant_id=a.restaurant_id and upper(i.sku)=a.menu_sku
        where a.restaurant_id=g.restaurant_id and a.source_group_id=v_group_id
          and a.is_assigned and i.id=g.menu_item_id);
    return;
  elsif v_kind='option' then
    v_option_id:=p_payload->>'id'; v_group_id:=p_payload->>'group_id';
    if v_option_id is null or v_option_id<>p_entity_id or v_group_id is null
       or nullif(trim(p_payload->>'name'),'') is null
       or char_length(trim(p_payload->>'name'))>80
       or coalesce((p_payload->>'price_delta_paise')::integer,-1) not between 0 and 100000000 then
      raise exception 'Invalid Android modifier option payload' using errcode='22023';
    end if;
    insert into public.android_menu_modifier_options(
      restaurant_id,source_option_id,source_group_id,name,price_delta_paise,is_available,
      sort_order,created_at_utc_ms,updated_at_utc_ms
    ) values (
      p_restaurant_id,v_option_id,v_group_id,trim(p_payload->>'name'),
      (p_payload->>'price_delta_paise')::integer,
      coalesce((p_payload->>'is_available')::integer,1)=1 and p_operation<>'delete',
      coalesce((p_payload->>'sort_order')::integer,0),
      coalesce((p_payload->>'created_at_utc_ms')::bigint,(extract(epoch from v_now)*1000)::bigint),
      coalesce((p_payload->>'updated_at_utc_ms')::bigint,(extract(epoch from v_now)*1000)::bigint)
    ) on conflict (restaurant_id,source_option_id) do update set
      source_group_id=excluded.source_group_id,name=excluded.name,
      price_delta_paise=excluded.price_delta_paise,is_available=excluded.is_available,
      sort_order=excluded.sort_order,updated_at_utc_ms=excluded.updated_at_utc_ms;
    -- Reconcile every existing per-item projection of this shared Android group.
    for v_group_uuid in
      select id from public.menu_option_groups
       where restaurant_id=p_restaurant_id and sync_source_id=v_group_id
         and exists(select 1 from public.android_menu_modifier_assignments a
           join public.menu_items i on i.restaurant_id=a.restaurant_id and upper(i.sku)=a.menu_sku
          where a.restaurant_id=public.menu_option_groups.restaurant_id
            and a.source_group_id=v_group_id and a.is_assigned and i.id=public.menu_option_groups.menu_item_id)
    loop
      v_option_uuid := md5('android-option:'||v_option_id||':'||v_group_uuid::text)::uuid;
      insert into public.menu_item_options(
        id,restaurant_id,menu_item_id,option_group_id,option_type,name,
        price_delta_paise,is_active,sort_order,sync_source_id
      )
      select v_option_uuid,p_restaurant_id,g.menu_item_id,g.id,
        g.option_type,trim(p_payload->>'name'),(p_payload->>'price_delta_paise')::integer,
        coalesce((p_payload->>'is_available')::integer,1)=1,
        coalesce((p_payload->>'sort_order')::integer,0),v_option_id
      from public.menu_option_groups g where g.id=v_group_uuid
      on conflict (restaurant_id,id) do update set
        name=excluded.name,price_delta_paise=excluded.price_delta_paise,
        is_active=excluded.is_active,sort_order=excluded.sort_order,
        sync_source_id=excluded.sync_source_id;
    end loop;
    return;
  elsif v_kind='assignment' then
    v_sku:=upper(trim(p_payload->>'sku')); v_group_id:=p_payload->>'group_id';
    if v_sku is null or v_sku='' or v_group_id is null
       or jsonb_typeof(p_payload->'assigned')<>'boolean'
       or coalesce((p_payload->>'sort_order')::integer,0)<0 then
      raise exception 'Invalid Android modifier assignment payload' using errcode='22023';
    end if;
    if p_entity_id<>v_sku||':'||v_group_id then
      raise exception 'Modifier assignment identity mismatch' using errcode='22023';
    end if;
    if (select count(*) from public.menu_items where restaurant_id=p_restaurant_id and upper(sku)=v_sku)>1 then
      raise exception 'Shared menu SKU is ambiguous in this restaurant' using errcode='23505';
    end if;
    select id into v_item_id from public.menu_items
      where restaurant_id=p_restaurant_id and upper(sku)=v_sku;
    if v_item_id is null then
      raise exception 'Shared menu SKU must synchronize before modifier assignment' using errcode='23503';
    end if;
    select * into v_group from public.android_menu_modifier_groups
      where restaurant_id=p_restaurant_id and source_group_id=v_group_id;
    if not found then raise exception 'Modifier group must synchronize before assignment' using errcode='23503'; end if;
    insert into public.android_menu_modifier_assignments(
      restaurant_id,menu_sku,source_group_id,is_assigned,sort_order,updated_at
    ) values (
      p_restaurant_id,v_sku,v_group_id,(p_payload->>'assigned')::boolean,
      coalesce((p_payload->>'sort_order')::integer,0),v_now
    ) on conflict (restaurant_id,menu_sku,source_group_id) do update set
      is_assigned=excluded.is_assigned,sort_order=excluded.sort_order,updated_at=excluded.updated_at;
    v_group_uuid:=md5('android-group:'||v_group_id||':'||v_item_id::text)::uuid;
    if (p_payload->>'assigned')::boolean then
      insert into public.menu_option_groups(
        id,restaurant_id,menu_item_id,name,option_type,selection_mode,is_required,
        min_selections,max_selections,sort_order,is_active,sync_source_id
      ) values (
        v_group_uuid,p_restaurant_id,v_item_id,v_group.name,v_group.modifier_type,
        case when v_group.selection_max=1 then 'single' else 'multiple' end,
        v_group.selection_min>0,v_group.selection_min,v_group.selection_max,
        coalesce((p_payload->>'sort_order')::integer,0),v_group.is_active,v_group_id
      ) on conflict (restaurant_id,id) do update set
        name=excluded.name,option_type=excluded.option_type,
        selection_mode=excluded.selection_mode,is_required=excluded.is_required,
        min_selections=excluded.min_selections,max_selections=excluded.max_selections,
        sort_order=excluded.sort_order,is_active=excluded.is_active;
      for v_option in select * from public.android_menu_modifier_options
        where restaurant_id=p_restaurant_id and source_group_id=v_group_id
      loop
        v_option_uuid:=md5('android-option:'||v_option.source_option_id||':'||v_group_uuid::text)::uuid;
        insert into public.menu_item_options(
          id,restaurant_id,menu_item_id,option_group_id,option_type,name,
          price_delta_paise,is_active,sort_order,sync_source_id
        ) values (
          v_option_uuid,p_restaurant_id,v_item_id,v_group_uuid,v_group.modifier_type,
          v_option.name,v_option.price_delta_paise,v_option.is_available,
          v_option.sort_order,v_option.source_option_id
        ) on conflict (restaurant_id,id) do update set
          name=excluded.name,price_delta_paise=excluded.price_delta_paise,
          is_active=excluded.is_active,sort_order=excluded.sort_order;
      end loop;
    else
      update public.menu_option_groups set is_active=false,updated_at=v_now
       where restaurant_id=p_restaurant_id and id=v_group_uuid;
      update public.menu_item_options set is_active=false
       where restaurant_id=p_restaurant_id and option_group_id=v_group_uuid;
    end if;
    return;
  end if;
  raise exception 'Unsupported Android menu customization kind' using errcode='22023';
end
$bridge$;

alter function public.apply_sync_canonical_entity(uuid,uuid,text,text,text,jsonb)
  rename to apply_sync_canonical_entity_pr4_base;

create or replace function public.apply_sync_canonical_entity(
  p_actor_user_id uuid,p_restaurant_id uuid,p_entity_type text,p_entity_id text,
  p_operation text,p_payload jsonb
) returns void
language plpgsql security definer set search_path=''
as $bridge$
declare
  v_payload jsonb:=p_payload;
  v_item_id uuid;
  v_group_id uuid;
  v_entity_uuid uuid;
  v_source_id text;
begin
  if p_entity_type='menu_customization' then
    perform public.apply_android_menu_customization(
      p_actor_user_id,p_restaurant_id,p_entity_id,p_operation,p_payload
    );
    return;
  end if;

  if p_entity_type in ('menu_option_group','menu_item_option') then
    if p_operation not in ('upsert','delete') then
      raise exception 'Unsupported modifier operation' using errcode='22023';
    end if;
    v_source_id:=p_payload->>'menu_item_id';
    if v_source_id is null then raise exception 'Modifier menu item is required' using errcode='22023'; end if;
    select id into v_item_id from public.menu_items
     where restaurant_id=p_restaurant_id and
       (sync_source_id=v_source_id or id::text=v_source_id or replace(id::text,'-','')=lower(v_source_id));
    if v_item_id is null then
      raise exception 'Modifier menu item does not exist in this restaurant' using errcode='23503';
    end if;
    v_payload:=jsonb_set(v_payload,'{menu_item_id}',to_jsonb(v_item_id::text),true);

    if p_entity_type='menu_option_group' then
      select id into v_entity_uuid from public.menu_option_groups
       where restaurant_id=p_restaurant_id and menu_item_id=v_item_id
         and (sync_source_id=p_entity_id or id::text=p_entity_id);
      if v_entity_uuid is null then
        if p_entity_id ~* '^[0-9a-f]{32}$' then v_entity_uuid:=lpad(p_entity_id,32,'0')::uuid;
        else v_entity_uuid:=md5('android-group:'||p_entity_id||':'||v_item_id::text)::uuid; end if;
      end if;
      v_payload:=jsonb_set(v_payload,'{id}',to_jsonb(v_entity_uuid::text),true);
    else
      v_source_id:=p_payload->>'option_group_id';
      select id into v_group_id from public.menu_option_groups
       where restaurant_id=p_restaurant_id and menu_item_id=v_item_id
         and (sync_source_id=v_source_id or id::text=v_source_id or id::text=lpad(v_source_id,32,'0'));
      if v_group_id is null then
        raise exception 'Modifier option group does not exist for this menu item' using errcode='23503';
      end if;
      v_payload:=jsonb_set(v_payload,'{option_group_id}',to_jsonb(v_group_id::text),true);
      select id into v_entity_uuid from public.menu_item_options
       where restaurant_id=p_restaurant_id and menu_item_id=v_item_id
         and (sync_source_id=p_entity_id or id::text=p_entity_id);
      if v_entity_uuid is null then
        if p_entity_id ~* '^[0-9a-f]{32}$' then v_entity_uuid:=lpad(p_entity_id,32,'0')::uuid;
        else v_entity_uuid:=md5('android-option:'||p_entity_id||':'||v_group_id::text)::uuid; end if;
      end if;
      v_payload:=jsonb_set(v_payload,'{id}',to_jsonb(v_entity_uuid::text),true);
    end if;
    perform public.apply_sync_canonical_entity_pr4_base(
      p_actor_user_id,p_restaurant_id,p_entity_type,v_entity_uuid::text,p_operation,v_payload
    );
    if p_operation='upsert' and p_entity_type='menu_option_group' then
      update public.menu_option_groups set sync_source_id=p_entity_id
       where restaurant_id=p_restaurant_id and id=v_entity_uuid;
    elsif p_operation='upsert' and p_entity_type='menu_item_option' then
      update public.menu_item_options set sync_source_id=p_entity_id
       where restaurant_id=p_restaurant_id and id=v_entity_uuid;
    end if;
    return;
  end if;

  perform public.apply_sync_canonical_entity_pr4_base(
    p_actor_user_id,p_restaurant_id,p_entity_type,p_entity_id,p_operation,p_payload
  );
end
$bridge$;

revoke all on function public.apply_android_menu_customization(uuid,uuid,text,text,jsonb) from public,anon,authenticated;
grant execute on function public.apply_android_menu_customization(uuid,uuid,text,text,jsonb) to service_role;
revoke all on function public.apply_sync_canonical_entity(uuid,uuid,text,text,text,jsonb) from public,anon,authenticated;
grant execute on function public.apply_sync_canonical_entity(uuid,uuid,text,text,text,jsonb) to service_role;
grant execute on function public.apply_sync_canonical_entity_pr4_base(uuid,uuid,text,text,text,jsonb) to service_role;

-- Emit source IDs for the parent references too, so Web-originated modifiers
-- can be reconstructed against Android's existing local menu and group IDs.
create or replace function public.emit_web_catalogue_change()
returns trigger language plpgsql security definer set search_path=''
as $emit$
declare
  v_row jsonb;
  v_restaurant_id uuid;
  v_entity_id text;
  v_entity_type text;
  v_operation text;
  v_device_id uuid;
  v_actor_id uuid;
  v_parent_id text;
begin
  if coalesce(current_setting('app.sync_ingestion',true),'false')='true' then
    if tg_op='DELETE' then return old; else return new; end if;
  end if;
  if tg_op='DELETE' then v_row:=to_jsonb(old); v_operation:='delete';
  else v_row:=to_jsonb(new); v_operation:='upsert'; end if;
  v_restaurant_id:=(v_row->>'restaurant_id')::uuid;
  v_entity_id:=coalesce(v_row->>'sync_source_id',v_row->>'id');

  if tg_table_name='menu_items' and nullif(v_row->>'category_id','') is not null then
    select coalesce(c.sync_source_id,c.id::text) into v_parent_id
      from public.menu_categories c where c.restaurant_id=v_restaurant_id
       and c.id=(v_row->>'category_id')::uuid;
    if v_parent_id is not null then v_row:=jsonb_set(v_row,'{category_id}',to_jsonb(v_parent_id),true); end if;
  elsif tg_table_name in ('menu_option_groups','menu_item_options') then
    select coalesce(i.sync_source_id,i.id::text) into v_parent_id
      from public.menu_items i where i.restaurant_id=v_restaurant_id
       and i.id=(v_row->>'menu_item_id')::uuid;
    if v_parent_id is not null then v_row:=jsonb_set(v_row,'{menu_item_id}',to_jsonb(v_parent_id),true); end if;
    if tg_table_name='menu_item_options' and nullif(v_row->>'option_group_id','') is not null then
      select coalesce(g.sync_source_id,g.id::text) into v_parent_id
        from public.menu_option_groups g where g.restaurant_id=v_restaurant_id
         and g.id=(v_row->>'option_group_id')::uuid;
      if v_parent_id is not null then v_row:=jsonb_set(v_row,'{option_group_id}',to_jsonb(v_parent_id),true); end if;
    end if;
  elsif tg_table_name='dining_tables' and nullif(v_row->>'section_id','') is not null then
    select coalesce(s.sync_source_id,s.id::text) into v_parent_id
      from public.dining_table_sections s where s.restaurant_id=v_restaurant_id
       and s.id=(v_row->>'section_id')::uuid;
    if v_parent_id is not null then v_row:=jsonb_set(v_row,'{section_id}',to_jsonb(v_parent_id),true); end if;
  end if;

  v_row:=jsonb_set(v_row,'{id}',to_jsonb(v_entity_id),true);
  v_entity_type:=case tg_table_name
    when 'menu_categories' then 'menu_category'
    when 'menu_items' then 'menu_item'
    when 'menu_option_groups' then 'menu_option_group'
    when 'menu_item_options' then 'menu_item_option'
    when 'dining_table_sections' then 'dining_table_section'
    when 'dining_tables' then 'dining_table' else null end;
  if v_entity_type is null or v_entity_id is null then
    raise exception 'Unsupported Web catalogue change source' using errcode='22023';
  end if;
  select d.id into v_device_id from public.pos_devices d
   where d.restaurant_id=v_restaurant_id and d.platform='web'
     and d.display_name='Web POS Sync' and d.status='active'
   order by d.created_at,d.id limit 1;
  if v_device_id is null then
    select r.created_by into v_actor_id from public.restaurants r
     where r.id=v_restaurant_id and r.status='active';
    if v_actor_id is null then raise exception 'Active restaurant owner is required for Web sync attribution' using errcode='42501'; end if;
    insert into public.pos_devices(restaurant_id,display_name,app_role,platform,status,registered_by)
    values(v_restaurant_id,'Web POS Sync','master','web','active',v_actor_id) returning id into v_device_id;
  end if;
  insert into public.cloud_change_events(restaurant_id,source_device_id,entity_type,entity_id,operation,schema_version,payload)
  values(v_restaurant_id,v_device_id,v_entity_type,v_entity_id,v_operation,1,v_row);
  if tg_op='DELETE' then return old; else return new; end if;
end
$emit$;

notify pgrst,'reload schema';
commit;
