begin;
-- Normalize the cloud catalogue metadata columns used by Android and Web.
alter table public.menu_items
 add column if not exists tax_rate_basis_points integer not null default 0,
 add column if not exists is_vegetarian boolean not null default true,
 add column if not exists catalog_source_id text,
 add column if not exists source_page integer,
 add column if not exists needs_review boolean not null default false;
do $
begin
 if not exists(select 1 from pg_constraint where conrelid='public.menu_items'::regclass and conname='menu_items_tax_rate_basis_points_check') then
  alter table public.menu_items add constraint menu_items_tax_rate_basis_points_check
   check(tax_rate_basis_points between 0 and 10000);
 end if;
end $;
alter function public.apply_sync_canonical_entity(uuid,uuid,text,text,text,jsonb)
  rename to apply_sync_canonical_entity_pr2;
alter table public.dining_tables add column if not exists section_id uuid;
do $$
begin
 if not exists (select 1 from pg_constraint where conrelid='public.dining_tables'::regclass and conname='dining_tables_restaurant_section_fk') then
  alter table public.dining_tables add constraint dining_tables_restaurant_section_fk
   foreign key (restaurant_id,section_id) references public.dining_table_sections(restaurant_id,id) on delete restrict;
 end if;
end $$;
create index if not exists dining_tables_restaurant_section_active_idx on public.dining_tables(restaurant_id,section_id,status,sort_order);
create or replace function public.apply_sync_canonical_entity(
 p_actor_user_id uuid,p_restaurant_id uuid,p_entity_type text,p_entity_id text,p_operation text,p_payload jsonb
) returns void language plpgsql security definer set search_path='' as $$
declare
 v_role text; v_id uuid; v_group_id uuid; v_menu_item_id uuid; v_section_id uuid;
 v_name text; v_sort_order integer; v_price_delta integer; v_is_active boolean;
 v_section_name text; v_shape text; v_x numeric; v_y numeric;
 v_selection_mode text; v_min integer; v_max integer;
begin
 if p_actor_user_id is null or p_restaurant_id is null or p_entity_id is null or p_payload is null or jsonb_typeof(p_payload)<>'object' then
  raise exception 'Invalid canonical sync identity or payload' using errcode='22023';
 end if;
 select m.role into v_role from public.restaurant_memberships m join public.restaurants r on r.id=m.restaurant_id
 where m.restaurant_id=p_restaurant_id and m.user_id=p_actor_user_id and m.status='active' and r.status='active';
 if not found then raise exception 'Active restaurant membership required' using errcode='42501'; end if;
 if v_role not in ('owner','manager') then raise exception 'Only owners and managers can synchronize menu and restaurant setup' using errcode='42501'; end if;
 if p_operation not in ('upsert','delete') then raise exception 'Unsupported canonical operation' using errcode='22023'; end if;
 if p_payload ? 'id' and p_payload->>'id'<>p_entity_id then raise exception 'Payload entity ID does not match operation identity' using errcode='22023'; end if;
 begin v_id:=p_entity_id::uuid;
 exception when invalid_text_representation then raise exception 'Canonical entity ID must be a UUID' using errcode='22023'; end;

 if p_entity_type in ('menu_category','menu_item') then
  perform public.apply_sync_canonical_entity_pr2(p_actor_user_id,p_restaurant_id,p_entity_type,p_entity_id,p_operation,p_payload);
  if p_operation='upsert' and p_entity_type='menu_item' then
   update public.menu_items set
    tax_rate_basis_points=coalesce((p_payload->>'tax_rate_basis_points')::integer,tax_rate_basis_points),
    is_vegetarian=coalesce((p_payload->>'is_vegetarian')::boolean,is_vegetarian),
    catalog_source_id=coalesce(nullif(p_payload->>'catalog_source_id',''),catalog_source_id),
    source_page=coalesce((p_payload->>'source_page')::integer,source_page),
    needs_review=coalesce((p_payload->>'needs_review')::boolean,needs_review),updated_at=now()
   where restaurant_id=p_restaurant_id and id=v_id;
  end if;
  return;
 end if;

 if p_entity_type='dining_table' then
  perform public.apply_sync_canonical_entity_pr2(p_actor_user_id,p_restaurant_id,p_entity_type,p_entity_id,p_operation,p_payload);
  if p_operation='upsert' then
   v_section_id:=null;
   if nullif(p_payload->>'section_id','') is not null and p_payload->>'section_id'<>'default-main-floor' then
    begin v_section_id:=(p_payload->>'section_id')::uuid;
    exception when invalid_text_representation then raise exception 'Dining table section_id must be a UUID or default-main-floor' using errcode='22023'; end;
    if not exists(select 1 from public.dining_table_sections s where s.restaurant_id=p_restaurant_id and s.id=v_section_id and s.is_active) then
     raise exception 'Dining table section is not active in this restaurant' using errcode='23503';
    end if;
   end if;
   v_shape:=coalesce(p_payload->>'shape','rectangle');
   if v_shape not in ('rectangle','round','square') then raise exception 'Invalid dining table shape' using errcode='22023'; end if;
   v_x:=coalesce((p_payload->>'position_x')::numeric,0); v_y:=coalesce((p_payload->>'position_y')::numeric,0);
   if v_x<0 or v_x>1 or v_y<0 or v_y>1 then raise exception 'Dining table position must be between 0 and 1' using errcode='22023'; end if;
   v_section_name:=nullif(trim(p_payload->>'section'),'');
   if v_section_name is null and v_section_id is not null then
    select s.name into v_section_name from public.dining_table_sections s where s.restaurant_id=p_restaurant_id and s.id=v_section_id;
   end if;
   update public.dining_tables set section_id=v_section_id,section=coalesce(v_section_name,section,'Main'),
    shape=v_shape,position_x=v_x,position_y=v_y,updated_at=now()
   where restaurant_id=p_restaurant_id and id=v_id;
  end if;
  return;
 end if;

 if p_entity_type='dining_table_section' then
  if p_operation='delete' then
   update public.dining_table_sections set is_active=false,updated_at=now() where restaurant_id=p_restaurant_id and id=v_id;
   if not found then raise exception 'Dining table section does not exist in this restaurant' using errcode='P0002'; end if;
   return;
  end if;
  v_name:=nullif(trim(p_payload->>'name'),'');
  if v_name is null or char_length(v_name)>60 then raise exception 'Dining floor name is required (max 60 characters)' using errcode='22023'; end if;
  v_sort_order:=coalesce((p_payload->>'sort_order')::integer,0); v_is_active:=coalesce((p_payload->>'is_active')::boolean,true);
  insert into public.dining_table_sections(id,restaurant_id,name,sort_order,is_active,updated_at)
  values(v_id,p_restaurant_id,v_name,v_sort_order,v_is_active,now())
  on conflict(restaurant_id,id) do update set name=excluded.name,sort_order=excluded.sort_order,is_active=excluded.is_active,updated_at=now();
  return;
 end if;

 if p_entity_type='menu_option_group' then
  if p_operation='delete' then
   update public.menu_option_groups set is_active=false,updated_at=now() where restaurant_id=p_restaurant_id and id=v_id;
   if not found then raise exception 'Menu option group not found' using errcode='P0002'; end if;
   return;
  end if;
  v_menu_item_id:=nullif(p_payload->>'menu_item_id','')::uuid;
  v_name:=nullif(trim(p_payload->>'name'),''); v_selection_mode:=coalesce(p_payload->>'selection_mode','multiple');
  v_min:=coalesce((p_payload->>'min_selections')::integer,0); v_max:=coalesce((p_payload->>'max_selections')::integer,20);
  v_is_active:=coalesce((p_payload->>'is_active')::boolean,true); v_sort_order:=coalesce((p_payload->>'sort_order')::integer,0);
  if v_menu_item_id is null or v_name is null or char_length(v_name)>80 or coalesce(p_payload->>'option_type','') not in ('variant','addon')
   or v_selection_mode not in ('single','multiple') or v_min<0 or v_max<1 or v_max>20 or v_min>v_max
   or (coalesce((p_payload->>'is_required')::boolean,false) and v_min<1) or (v_selection_mode='single' and v_max<>1) then
   raise exception 'Invalid menu option group payload' using errcode='22023';
  end if;
  insert into public.menu_option_groups(id,restaurant_id,menu_item_id,name,option_type,selection_mode,is_required,min_selections,max_selections,sort_order,is_active,updated_at)
  values(v_id,p_restaurant_id,v_menu_item_id,v_name,p_payload->>'option_type',v_selection_mode,
   coalesce((p_payload->>'is_required')::boolean,false),v_min,v_max,v_sort_order,v_is_active,now())
  on conflict(restaurant_id,id) do update set menu_item_id=excluded.menu_item_id,name=excluded.name,option_type=excluded.option_type,
   selection_mode=excluded.selection_mode,is_required=excluded.is_required,min_selections=excluded.min_selections,
   max_selections=excluded.max_selections,sort_order=excluded.sort_order,is_active=excluded.is_active,updated_at=now();
  return;
 end if;

 if p_entity_type='menu_item_option' then
  if p_operation='delete' then
   update public.menu_item_options set is_active=false where restaurant_id=p_restaurant_id and id=v_id;
   if not found then raise exception 'Menu item option not found' using errcode='P0002'; end if;
   return;
  end if;
  v_menu_item_id:=nullif(p_payload->>'menu_item_id','')::uuid; v_group_id:=nullif(p_payload->>'option_group_id','')::uuid;
  v_name:=nullif(trim(p_payload->>'name'),''); v_price_delta:=coalesce((p_payload->>'price_delta_paise')::integer,0);
  v_sort_order:=coalesce((p_payload->>'sort_order')::integer,0); v_is_active:=coalesce((p_payload->>'is_active')::boolean,true);
  if v_menu_item_id is null or v_group_id is null or v_name is null or char_length(v_name)>80 or v_price_delta<0 or v_price_delta>100000000
   or coalesce(p_payload->>'option_type','') not in ('variant','addon') then
   raise exception 'Invalid menu item option payload' using errcode='22023';
  end if;
  if not exists(select 1 from public.menu_option_groups g where g.restaurant_id=p_restaurant_id and g.id=v_group_id and g.menu_item_id=v_menu_item_id and g.is_active) then
   raise exception 'Menu option group does not belong to this menu item' using errcode='23503';
  end if;
  insert into public.menu_item_options(id,restaurant_id,menu_item_id,option_group_id,option_type,name,price_delta_paise,is_active,sort_order)
  values(v_id,p_restaurant_id,v_menu_item_id,v_group_id,p_payload->>'option_type',v_name,v_price_delta,v_is_active,v_sort_order)
  on conflict(restaurant_id,id) do update set menu_item_id=excluded.menu_item_id,option_group_id=excluded.option_group_id,
   option_type=excluded.option_type,name=excluded.name,price_delta_paise=excluded.price_delta_paise,is_active=excluded.is_active,sort_order=excluded.sort_order;
  return;
 end if;
 raise exception 'Unsupported canonical entity type: %',p_entity_type using errcode='22023';
end;
$$;
revoke all on function public.apply_sync_canonical_entity(uuid,uuid,text,text,text,jsonb) from public,anon,authenticated;
grant execute on function public.apply_sync_canonical_entity(uuid,uuid,text,text,text,jsonb) to service_role;
notify pgrst,'reload schema';
commit;
