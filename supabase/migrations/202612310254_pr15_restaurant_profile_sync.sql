-- PR15: shared tenant-bound restaurant profile synchronization.
begin;
alter table public.web_pos_restaurant_profiles
  add column if not exists currency_code text not null default 'INR' check(currency_code ~ '^[A-Z]{3}$'),
  add column if not exists gst_supply_type text not null default 'intra_state' check(gst_supply_type in ('intra_state','inter_state')),
  add column if not exists enabled_order_types jsonb not null default '["dine_in","pickup","delivery"]'::jsonb check(jsonb_typeof(enabled_order_types)='array'),
  add column if not exists enabled_modules jsonb not null default '["billing","menu","orders","kitchen","tables","inventory","reports"]'::jsonb check(jsonb_typeof(enabled_modules)='array');

alter function public.apply_sync_canonical_entity(uuid,uuid,text,text,text,jsonb)
 rename to apply_sync_canonical_entity_pre_profile;

create or replace function public.apply_sync_canonical_entity(
 p_actor_user_id uuid,p_restaurant_id uuid,p_entity_type text,p_entity_id text,
 p_operation text,p_payload jsonb
) returns void language plpgsql security definer set search_path=''
as $$
declare
 v_role text; v_id uuid; v_name text; v_business_type text; v_tax_mode text;
 v_gst_treatment text; v_gst_supply_type text; v_currency text; v_gstin text;
 v_order_types jsonb; v_modules jsonb;
begin
 if p_entity_type <> 'restaurant_profile' then
  perform public.apply_sync_canonical_entity_pre_profile(
   p_actor_user_id,p_restaurant_id,p_entity_type,p_entity_id,p_operation,p_payload);
  return;
 end if;
 if p_actor_user_id is null or p_restaurant_id is null or p_entity_id is null
    or p_payload is null or jsonb_typeof(p_payload)<>'object'
    or p_operation is distinct from 'upsert' then
  raise exception 'Invalid restaurant profile sync operation' using errcode='22023';
 end if;
 if p_payload->>'id' is distinct from p_entity_id
    or coalesce(p_payload->>'restaurant_id',p_entity_id) is distinct from p_entity_id then
  raise exception 'Restaurant profile identity does not match its tenant' using errcode='22023';
 end if;
 begin v_id:=p_entity_id::uuid;
 exception when invalid_text_representation then
  raise exception 'Restaurant profile tenant ID must be a UUID' using errcode='22023';
 end;
 if v_id<>p_restaurant_id then
  raise exception 'Restaurant profile cannot be written across tenants' using errcode='42501';
 end if;
 select m.role into v_role from public.restaurant_memberships m
  join public.restaurants r on r.id=m.restaurant_id
  where m.restaurant_id=p_restaurant_id and m.user_id=p_actor_user_id
   and m.status='active' and r.status='active';
 if not found or v_role not in ('owner','manager') then
  raise exception 'Only active restaurant owners and managers can update the profile' using errcode='42501';
 end if;
 v_name:=nullif(trim(coalesce(p_payload->>'display_name',p_payload->>'restaurant_name')),'');
 v_business_type:=coalesce(p_payload->>'business_type','full_service');
 v_tax_mode:=coalesce(p_payload->>'tax_mode','exclusive');
 v_gst_treatment:=coalesce(p_payload->>'gst_treatment','not_registered');
 v_gst_supply_type:=coalesce(p_payload->>'gst_supply_type','intra_state');
 v_currency:=coalesce(p_payload->>'currency_code','INR');
 v_gstin:=nullif(trim(p_payload->>'gstin'),'');
 v_order_types:=coalesce(p_payload->'enabled_order_types','["dine_in","pickup","delivery"]'::jsonb);
 v_modules:=coalesce(p_payload->'enabled_modules','["billing","menu","orders","kitchen","tables","inventory","reports"]'::jsonb);
 if v_name is null or char_length(v_name)>160
  or v_business_type not in ('full_service','quick_service','cafe','bakery_sweets','cloud_kitchen','catering','other')
  or v_tax_mode not in ('inclusive','exclusive')
  or v_gst_treatment not in ('not_registered','restaurant_5','specified_premises_18','exempt')
  or v_gst_supply_type not in ('intra_state','inter_state')
  or v_currency !~ '^[A-Z]{3}$'
  or jsonb_typeof(v_order_types)<>'array' or jsonb_typeof(v_modules)<>'array' then
  raise exception 'Restaurant profile fields or enabled features are invalid' using errcode='22023';
 end if;
 if jsonb_array_length(v_order_types)<1 or jsonb_array_length(v_modules)<1 then
  raise exception 'At least one order type and module must remain enabled' using errcode='22023';
 end if;
 if exists (
   select 1 from jsonb_array_elements_text(v_order_types) as e(value)
   where value not in ('dine_in','pickup','delivery')
 ) or exists (
   select 1 from jsonb_array_elements_text(v_modules) as e(value)
   where value not in ('billing','menu','orders','kitchen','tables','inventory','reports')
 ) then
  raise exception 'Restaurant profile contains an unsupported order type or module' using errcode='22023';
 end if;
 if not (v_order_types ? 'dine_in' or v_order_types ? 'pickup' or v_order_types ? 'delivery')
   or not (v_modules ? 'billing') or not (v_modules ? 'orders') then
  raise exception 'Restaurant profile must keep an order type, billing and orders enabled' using errcode='22023';
 end if;
 if v_gst_treatment in ('restaurant_5','specified_premises_18') and v_gstin is null then
  raise exception 'GSTIN is required for the selected taxable GST treatment' using errcode='22023';
 end if;
 update public.restaurants set name=v_name,updated_at=now() where id=p_restaurant_id;
 insert into public.web_pos_restaurant_profiles(
  restaurant_id,display_name,business_type,gstin,gst_treatment,tax_mode,
  currency_code,gst_supply_type,enabled_order_types,enabled_modules,
  phone,email,address,updated_by,updated_at
 ) values (
  p_restaurant_id,v_name,v_business_type,v_gstin,v_gst_treatment,v_tax_mode,
  v_currency,v_gst_supply_type,v_order_types,v_modules,
  nullif(trim(p_payload->>'phone'),''),nullif(trim(p_payload->>'email'),''),
  nullif(trim(p_payload->>'address'),''),p_actor_user_id,now()
 )
 on conflict(restaurant_id) do update set
  display_name=excluded.display_name,business_type=excluded.business_type,
  gstin=excluded.gstin,gst_treatment=excluded.gst_treatment,tax_mode=excluded.tax_mode,
  currency_code=excluded.currency_code,gst_supply_type=excluded.gst_supply_type,
  enabled_order_types=excluded.enabled_order_types,enabled_modules=excluded.enabled_modules,
  phone=excluded.phone,email=excluded.email,address=excluded.address,
  updated_by=excluded.updated_by,updated_at=now();
end;
$$;
revoke all on function public.apply_sync_canonical_entity(uuid,uuid,text,text,text,jsonb) from public,anon,authenticated;
grant execute on function public.apply_sync_canonical_entity(uuid,uuid,text,text,text,jsonb) to service_role;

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
