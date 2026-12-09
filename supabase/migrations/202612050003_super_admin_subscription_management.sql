-- Atomic, audited Super Admin plan and subscription administration.
begin;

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
declare v_id uuid;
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
     or p_features is null or jsonb_typeof(p_features)<>'object' then
    raise exception 'Invalid subscription plan' using errcode='22023';
  end if;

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
    'subscription_plan',v_id::text,jsonb_build_object('code',p_code,'is_active',coalesce(p_is_active,true)));
  return v_id;
end;
$$;

create or replace function public.set_restaurant_subscription(
  p_actor_user_id uuid,
  p_restaurant_id uuid,
  p_plan_id uuid,
  p_status text,
  p_period_starts_at timestamptz default null,
  p_period_ends_at timestamptz default null,
  p_trial_ends_at timestamptz default null,
  p_override_reason text default null
)
returns uuid
language plpgsql security definer set search_path = ''
as $$
declare v_id uuid;
begin
  if auth.role() <> 'service_role' then
    raise exception 'Trusted service required' using errcode='42501';
  end if;
  if p_status not in ('trialing','active','past_due','suspended','cancelled','expired') then
    raise exception 'Invalid subscription status' using errcode='22023';
  end if;
  if p_period_starts_at is not null and p_period_ends_at is not null and p_period_ends_at<p_period_starts_at then
    raise exception 'Invalid billing period' using errcode='22023';
  end if;
  if p_trial_ends_at is not null and p_trial_ends_at<now() and p_status='trialing' then
    raise exception 'Trial end must be in the future' using errcode='22023';
  end if;
  if not exists(select 1 from public.restaurants where id=p_restaurant_id) then
    raise exception 'Restaurant not found' using errcode='P0002';
  end if;
  if p_plan_id is not null and not exists(select 1 from public.subscription_plans where id=p_plan_id) then
    raise exception 'Plan not found' using errcode='P0002';
  end if;

  insert into public.restaurant_subscriptions(
    restaurant_id,plan_id,status,trial_started_at,trial_ends_at,
    current_period_starts_at,current_period_ends_at,override_reason,cancelled_at
  ) values (
    p_restaurant_id,p_plan_id,p_status,
    case when p_status='trialing' then now() else null end,
    case when p_status='trialing' then coalesce(p_trial_ends_at,now()+interval '7 days') else null end,
    p_period_starts_at,p_period_ends_at,p_override_reason,
    case when p_status='cancelled' then now() else null end
  )
  on conflict(restaurant_id) do update set
    plan_id=excluded.plan_id,status=excluded.status,
    trial_started_at=case when excluded.status='trialing' then coalesce(public.restaurant_subscriptions.trial_started_at,now()) else public.restaurant_subscriptions.trial_started_at end,
    trial_ends_at=case when excluded.status='trialing' then excluded.trial_ends_at else public.restaurant_subscriptions.trial_ends_at end,
    current_period_starts_at=excluded.current_period_starts_at,
    current_period_ends_at=excluded.current_period_ends_at,
    override_reason=excluded.override_reason,cancelled_at=excluded.cancelled_at,updated_at=now()
  returning id into v_id;

  insert into public.platform_audit_events(actor_user_id,action,target_type,target_id,details)
  values(p_actor_user_id,'restaurant_subscription_changed','restaurant_subscription',v_id::text,
    jsonb_build_object('restaurant_id',p_restaurant_id,'plan_id',p_plan_id,'status',p_status,'reason',p_override_reason));
  return v_id;
end;
$$;

revoke all on function public.save_subscription_plan(uuid,uuid,text,text,text,integer,integer,integer,integer,integer,jsonb,boolean) from public,anon,authenticated;
revoke all on function public.set_restaurant_subscription(uuid,uuid,uuid,text,timestamptz,timestamptz,timestamptz,text) from public,anon,authenticated;
grant execute on function public.save_subscription_plan(uuid,uuid,text,text,text,integer,integer,integer,integer,integer,jsonb,boolean) to service_role;
grant execute on function public.set_restaurant_subscription(uuid,uuid,uuid,text,timestamptz,timestamptz,timestamptz,text) to service_role;

commit;
