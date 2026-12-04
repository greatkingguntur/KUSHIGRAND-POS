-- Super Admin approval is the gate that activates a restaurant's Master POS.
-- Existing SQLite/LAN operation is unchanged; this only governs cloud access.
begin;

alter table public.restaurants drop constraint if exists restaurants_status_check;
alter table public.restaurants
  add constraint restaurants_status_check
  check (status in ('pending','active','suspended','closed'));
alter table public.restaurants alter column status set default 'pending';

-- Approval and suspension are audited atomically. An owner-created restaurant
-- remains pending until a platform administrator explicitly approves it.
create or replace function public.set_restaurant_platform_status(
  p_actor_user_id uuid,
  p_restaurant_id uuid,
  p_status text,
  p_reason text default null
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_restaurant public.restaurants%rowtype;
  v_previous_status text;
  v_action text;
begin
  if auth.role() <> 'service_role' then
    raise exception 'Trusted service required' using errcode = '42501';
  end if;
  if p_actor_user_id is null then
    raise exception 'Platform administrator is required' using errcode = '22023';
  end if;
  if p_status not in ('active','suspended') then
    raise exception 'Unsupported platform status' using errcode = '22023';
  end if;
  if p_reason is not null and char_length(p_reason)>500 then
    raise exception 'Reason is too long' using errcode = '22023';
  end if;

  select status into v_previous_status
    from public.restaurants where id=p_restaurant_id for update;
  if not found then
    raise exception 'Restaurant not found' using errcode = 'P0002';
  end if;

  update public.restaurants set status=p_status,updated_at=now()
   where id=p_restaurant_id returning * into v_restaurant;

  v_action := case
    when p_status='active' and v_previous_status='pending' then 'restaurant_approved'
    when p_status='active' then 'restaurant_reactivated'
    else 'restaurant_suspended'
  end;

  insert into public.platform_audit_events(actor_user_id,action,target_type,target_id,details)
  values(p_actor_user_id,v_action,'restaurant',p_restaurant_id::text,
    jsonb_build_object('reason',p_reason,'previous_status',v_previous_status,'new_status',p_status));

  return jsonb_build_object(
    'id',v_restaurant.id,'name',v_restaurant.name,
    'previous_status',v_previous_status,'status',v_restaurant.status,
    'master_pos_authorized',(v_restaurant.status='active')
  );
end;
$$;
revoke all on function public.set_restaurant_platform_status(uuid,uuid,text,text) from public,anon,authenticated;
grant execute on function public.set_restaurant_platform_status(uuid,uuid,text,text) to service_role;

-- A restaurant may register its Master terminal after approval. Companion
-- terminals cannot be enrolled until at least one Master POS is active.
create or replace function public.register_pos_device(
  p_restaurant_id uuid,
  p_display_name text,
  p_app_role text,
  p_platform text default 'android',
  p_app_version text default null
)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_user_id uuid := (select auth.uid());
  v_device_id uuid;
  v_name text := trim(coalesce(p_display_name, ''));
  v_role text := lower(trim(coalesce(p_app_role, '')));
  v_platform text := lower(trim(coalesce(p_platform, 'android')));
begin
  if v_user_id is null then
    raise exception 'Authentication required' using errcode = '28000';
  end if;
  if not public.has_restaurant_role(p_restaurant_id, array['owner', 'manager']) then
    raise exception 'Only an active owner or manager can register POS devices' using errcode = '42501';
  end if;
  if char_length(v_name) < 1 or char_length(v_name) > 80 then
    raise exception 'Device name must contain 1 to 80 characters' using errcode = '22023';
  end if;
  if v_role not in ('master', 'billing', 'waiter', 'kitchen') then
    raise exception 'Unsupported POS app role' using errcode = '22023';
  end if;
  if v_platform not in ('android', 'ios', 'web', 'other') then
    raise exception 'Unsupported device platform' using errcode = '22023';
  end if;
  -- Billing is a supported standalone product. Waiter and Kitchen require Master.\n  if v_role in ('waiter', 'kitchen') and not exists (
    select 1 from public.pos_devices d
     where d.restaurant_id=p_restaurant_id and d.app_role='master' and d.status='active'
  ) then
    raise exception 'An active Master POS is required before registering Billing, Waiter or Kitchen POS' using errcode = '42501';
  end if;

  insert into public.pos_devices(
    restaurant_id,display_name,app_role,platform,app_version,status,registered_by
  ) values (
    p_restaurant_id,v_name,v_role,v_platform,
    nullif(trim(coalesce(p_app_version,'')),''),'pending',v_user_id
  ) returning id into v_device_id;

  insert into public.audit_events(restaurant_id,actor_user_id,action,entity_type,entity_id,details)
  values(p_restaurant_id,v_user_id,'pos_device_registered','pos_device',v_device_id::text,
    jsonb_build_object('display_name',v_name,'app_role',v_role,'status','pending'));
  return v_device_id;
end;
$$;
revoke all on function public.register_pos_device(uuid,text,text,text,text) from public;
grant execute on function public.register_pos_device(uuid,text,text,text,text) to authenticated;

-- Device activation is owner/manager controlled. Companion devices must still
-- have an active Master at the moment they are activated.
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
  v_user_id uuid := (select auth.uid());
  v_device_role text;
  v_updated integer;
begin
  if v_user_id is null then
    raise exception 'Authentication required' using errcode = '28000';
  end if;
  if not public.has_restaurant_role(p_restaurant_id,array['owner','manager']) then
    raise exception 'Only an active owner or manager can activate POS devices' using errcode = '42501';
  end if;
  select app_role into v_device_role from public.pos_devices
   where restaurant_id=p_restaurant_id and id=p_device_id and status='pending';
  if not found then return false; end if;
  -- Billing can activate independently; Waiter and Kitchen depend on Master.\n  if v_device_role in ('waiter', 'kitchen') and not exists (
    select 1 from public.pos_devices
     where restaurant_id=p_restaurant_id and app_role='master' and status='active'
  ) then
    raise exception 'Activate the Master POS before activating companion terminals' using errcode = '42501';
  end if;

  update public.pos_devices set status='active',updated_at=now()
   where restaurant_id=p_restaurant_id and id=p_device_id and status='pending';
  get diagnostics v_updated = row_count;
  if v_updated=1 then
    insert into public.audit_events(restaurant_id,actor_user_id,device_id,action,entity_type,entity_id)
    values(p_restaurant_id,v_user_id,p_device_id,'pos_device_activated','pos_device',p_device_id::text);
  end if;
  return v_updated=1;
end;
$$;
revoke all on function public.activate_pos_device(uuid,uuid) from public;
grant execute on function public.activate_pos_device(uuid,uuid) to authenticated;

commit;
