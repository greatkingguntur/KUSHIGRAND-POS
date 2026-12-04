-- Enforce app-level subscription entitlements for every POS terminal.
-- Plans explicitly list enabled apps in features.enabled_apps:
-- ["master","billing","waiter","kitchen"]. Missing entitlements deny access.
begin;

create or replace function public.restaurant_has_app_entitlement(
  p_restaurant_id uuid,
  p_app_role text
)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select exists (
    select 1
      from public.restaurants r
      join public.restaurant_subscriptions s on s.restaurant_id = r.id
      join public.subscription_plans p on p.id = s.plan_id
     where r.id = p_restaurant_id
       and r.status = 'active'
       and p.is_active = true
       and s.status in ('trialing','active')
       and (
         (s.status = 'trialing' and s.trial_ends_at is not null and s.trial_ends_at > now())
         or
         (s.status = 'active' and (s.current_period_ends_at is null or s.current_period_ends_at > now()))
       )
       and jsonb_typeof(p.features->'enabled_apps') = 'array'
       and (p.features->'enabled_apps') ? lower(trim(coalesce(p_app_role,'')))
  );
$$;
revoke all on function public.restaurant_has_app_entitlement(uuid,text) from public, anon;
grant execute on function public.restaurant_has_app_entitlement(uuid,text) to authenticated, service_role;

-- Validate plan entitlements at the trusted Super Admin write boundary.
create or replace function public.save_subscription_plan(
  p_actor_user_id uuid,
  p_plan_id uuid,
  p_code text,
  p_name text,
  p_description text,
  p_monthly_price_paise integer,
  p_annual_price_paise integer,
  p_trial_days integer,
  p_max_devices integer,
  p_max_staff integer,
  p_features jsonb,
  p_is_active boolean
)
returns uuid
language plpgsql security definer set search_path = ''
as $$
declare
  v_id uuid;
  v_app text;
begin
  if auth.role() <> 'service_role' then
    raise exception 'Trusted service required' using errcode='42501';
  end if;
  if p_code is null or p_code !~ '^[a-z0-9_]{2,40}$'
     or p_name is null or char_length(trim(p_name)) not between 2 and 80
     or coalesce(p_monthly_price_paise,-1)<0 or coalesce(p_annual_price_paise,-1)<0
     or coalesce(p_trial_days,-1) not between 0 and 90
     or coalesce(p_max_devices,0) not between 1 and 1000
     or coalesce(p_max_staff,0) not between 1 and 10000
     or p_features is null or jsonb_typeof(p_features)<>'object'
     or jsonb_typeof(p_features->'enabled_apps') is distinct from 'array'
     or coalesce(jsonb_array_length(p_features->'enabled_apps'),0)=0 then
    raise exception 'Invalid subscription plan or enabled_apps entitlement list' using errcode='22023';
  end if;

  for v_app in select jsonb_array_elements_text(p_features->'enabled_apps') loop
    if v_app not in ('master','billing','waiter','kitchen') then
      raise exception 'Unsupported app entitlement: %',v_app using errcode='22023';
    end if;
  end loop;

  if p_plan_id is null then
    insert into public.subscription_plans(code,name,description,monthly_price_paise,annual_price_paise,trial_days,max_devices,max_staff,features,is_active)
    values(p_code,trim(p_name),coalesce(p_description,''),p_monthly_price_paise,p_annual_price_paise,p_trial_days,p_max_devices,p_max_staff,p_features,coalesce(p_is_active,true))
    returning id into v_id;
  else
    update public.subscription_plans set
      code=p_code,name=trim(p_name),description=coalesce(p_description,''),
      monthly_price_paise=p_monthly_price_paise,annual_price_paise=p_annual_price_paise,
      trial_days=p_trial_days,max_devices=p_max_devices,max_staff=p_max_staff,
      features=p_features,is_active=coalesce(p_is_active,true),updated_at=now()
    where id=p_plan_id returning id into v_id;
    if v_id is null then raise exception 'Plan not found' using errcode='P0002'; end if;
  end if;

  insert into public.platform_audit_events(actor_user_id,action,target_type,target_id,details)
  values(p_actor_user_id,case when p_plan_id is null then 'subscription_plan_created' else 'subscription_plan_updated' end,
    'subscription_plan',v_id::text,jsonb_build_object('code',p_code,'is_active',coalesce(p_is_active,true),'enabled_apps',p_features->'enabled_apps'));
  return v_id;
end;
$$;

-- Device registration checks restaurant approval, subscription state and app entitlement.
create or replace function public.register_pos_device(
  p_restaurant_id uuid,
  p_display_name text,
  p_app_role text,
  p_platform text default 'android',
  p_app_version text default null
)
returns uuid
language plpgsql security definer set search_path = ''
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
  if not public.restaurant_has_app_entitlement(p_restaurant_id,v_role) then
    raise exception 'An active subscription with this POS app entitlement is required' using errcode = '42501';
  end if;
  -- Waiter and Kitchen share tables and routing configured by Master.
  if v_role in ('waiter', 'kitchen') and not exists (
    select 1 from public.pos_devices d
     where d.restaurant_id=p_restaurant_id and d.app_role='master' and d.status='active'
  ) then
    raise exception 'An active Master POS is required before registering Waiter or Kitchen POS' using errcode = '42501';
  end if;

  insert into public.pos_devices(restaurant_id,display_name,app_role,platform,app_version,status,registered_by)
  values(p_restaurant_id,v_name,v_role,v_platform,nullif(trim(coalesce(p_app_version,'')),''),'pending',v_user_id)
  returning id into v_device_id;

  insert into public.audit_events(restaurant_id,actor_user_id,action,entity_type,entity_id,details)
  values(p_restaurant_id,v_user_id,'pos_device_registered','pos_device',v_device_id::text,
    jsonb_build_object('display_name',v_name,'app_role',v_role,'status','pending'));
  return v_device_id;
end;
$$;
revoke all on function public.register_pos_device(uuid,text,text,text,text) from public;
grant execute on function public.register_pos_device(uuid,text,text,text,text) to authenticated;

-- Recheck entitlement at activation; a plan may have changed after registration.
create or replace function public.activate_pos_device(
  p_restaurant_id uuid,
  p_device_id uuid
)
returns boolean
language plpgsql security definer set search_path = ''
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
  if not public.restaurant_has_app_entitlement(p_restaurant_id,v_device_role) then
    raise exception 'An active subscription with this POS app entitlement is required' using errcode = '42501';
  end if;
  if v_device_role in ('waiter', 'kitchen') and not exists (
    select 1 from public.pos_devices
     where restaurant_id=p_restaurant_id and app_role='master' and status='active'
  ) then
    raise exception 'Activate the Master POS before activating Waiter or Kitchen POS' using errcode = '42501';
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
