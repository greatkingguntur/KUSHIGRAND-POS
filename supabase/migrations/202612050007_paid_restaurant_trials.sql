-- Restaurant-level commercial model with paid trials only.
-- A trial is never an entitlement until a verified payment reference is recorded.
begin;

alter table public.subscription_plans
  add column if not exists trial_price_paise integer not null default 0
    check (trial_price_paise >= 0);

-- Retire the previous free-trial default. Existing subscriptions already in a
-- free trial are expired rather than silently grandfathered into paid access.
update public.subscription_plans
   set trial_days = 0, updated_at = now()
 where trial_days > 0 and trial_price_paise = 0;

update public.restaurant_subscriptions
   set status = 'expired', trial_ends_at = now(), updated_at = now()
 where status = 'trialing';

alter table public.subscription_plans
  drop constraint if exists subscription_plans_paid_trial_check;
alter table public.subscription_plans
  add constraint subscription_plans_paid_trial_check
  check (trial_days = 0 or trial_price_paise > 0);

alter table public.restaurant_subscriptions
  add column if not exists trial_payment_reference text,
  add column if not exists trial_fee_paise integer,
  add column if not exists trial_paid_at timestamptz;

alter table public.restaurant_subscriptions
  drop constraint if exists restaurant_subscriptions_paid_trial_check;
alter table public.restaurant_subscriptions
  add constraint restaurant_subscriptions_paid_trial_check
  check (
    status <> 'trialing'
    or (
      trial_payment_reference is not null
      and char_length(trim(trial_payment_reference)) between 6 and 120
      and trial_fee_paise is not null and trial_fee_paise > 0
      and trial_paid_at is not null
    )
  );

create table if not exists public.subscription_payment_receipts (
  id uuid primary key default gen_random_uuid(),
  restaurant_id uuid not null references public.restaurants(id) on delete restrict,
  plan_id uuid not null references public.subscription_plans(id) on delete restrict,
  purpose text not null check (purpose in ('paid_trial','subscription')),
  amount_paise integer not null check (amount_paise > 0),
  currency text not null default 'INR' check (currency = 'INR'),
  provider text not null check (provider in ('manual_verified','razorpay')),
  provider_payment_reference text not null
    check (char_length(trim(provider_payment_reference)) between 6 and 120),
  status text not null default 'verified' check (status in ('verified','refunded','reversed')),
  verified_by uuid references auth.users(id) on delete set null,
  verified_at timestamptz not null default now(),
  created_at timestamptz not null default now(),
  unique(provider, provider_payment_reference)
);
create index if not exists subscription_payment_receipts_restaurant_idx
  on public.subscription_payment_receipts(restaurant_id, created_at desc);
alter table public.subscription_payment_receipts enable row level security;
revoke all on public.subscription_payment_receipts from public, anon, authenticated;
grant select, insert, update, delete on public.subscription_payment_receipts to service_role;

-- Disable the legacy free-trial bootstrap. All new trials use the paid path below.
drop function if exists public.start_restaurant_trial(uuid,uuid,integer);

-- Replace the plan RPC with a version that persists the paid trial price.
drop function if exists public.save_subscription_plan(uuid,uuid,text,text,text,integer,integer,integer,integer,integer,jsonb,boolean);
create function public.save_subscription_plan(
  p_actor_user_id uuid,
  p_plan_id uuid,
  p_code text,
  p_name text,
  p_description text,
  p_monthly_price_paise integer,
  p_annual_price_paise integer,
  p_trial_days integer,
  p_trial_price_paise integer,
  p_max_devices integer,
  p_max_staff integer,
  p_features jsonb,
  p_is_active boolean
)
returns uuid
language plpgsql security definer set search_path = ''
as $$
declare v_id uuid; v_app text;
begin
  if auth.role() <> 'service_role' then
    raise exception 'Trusted service required' using errcode='42501';
  end if;
  if p_actor_user_id is null or not exists (
    select 1 from public.platform_admins
     where user_id=p_actor_user_id and status='active'
  ) then
    raise exception 'Active platform administrator required' using errcode='42501';
  end if;
  if p_code is null or p_code !~ '^[a-z0-9_]{2,40}$'
     or p_name is null or char_length(trim(p_name)) not between 2 and 80
     or coalesce(p_monthly_price_paise,-1)<0
     or coalesce(p_annual_price_paise,-1)<0
     or coalesce(p_trial_days,-1) not between 0 and 90
     or coalesce(p_trial_price_paise,-1)<0
     or (p_trial_days > 0 and p_trial_price_paise = 0)
     or coalesce(p_max_devices,0) not between 1 and 1000
     or coalesce(p_max_staff,0) not between 1 and 10000
     or p_features is null or jsonb_typeof(p_features)<>'object'
     or jsonb_typeof(p_features->'enabled_apps') is distinct from 'array'
     or coalesce(jsonb_array_length(p_features->'enabled_apps'),0)=0 then
    raise exception 'Invalid plan: paid trials require a positive trial price' using errcode='22023';
  end if;
  for v_app in select jsonb_array_elements_text(p_features->'enabled_apps') loop
    if v_app not in ('master','billing','waiter','kitchen') then
      raise exception 'Unsupported app entitlement: %',v_app using errcode='22023';
    end if;
  end loop;

  if p_plan_id is null then
    insert into public.subscription_plans(
      code,name,description,monthly_price_paise,annual_price_paise,
      trial_days,trial_price_paise,max_devices,max_staff,features,is_active
    ) values (
      p_code,trim(p_name),coalesce(p_description,''),p_monthly_price_paise,
      p_annual_price_paise,p_trial_days,p_trial_price_paise,p_max_devices,
      p_max_staff,p_features,coalesce(p_is_active,true)
    ) returning id into v_id;
  else
    update public.subscription_plans set
      code=p_code,name=trim(p_name),description=coalesce(p_description,''),
      monthly_price_paise=p_monthly_price_paise,annual_price_paise=p_annual_price_paise,
      trial_days=p_trial_days,trial_price_paise=p_trial_price_paise,
      max_devices=p_max_devices,max_staff=p_max_staff,
      features=p_features,is_active=coalesce(p_is_active,true),updated_at=now()
    where id=p_plan_id returning id into v_id;
    if v_id is null then raise exception 'Plan not found' using errcode='P0002'; end if;
  end if;

  insert into public.platform_audit_events(actor_user_id,action,target_type,target_id,details)
  values(p_actor_user_id,case when p_plan_id is null then 'subscription_plan_created' else 'subscription_plan_updated' end,
    'subscription_plan',v_id::text,jsonb_build_object(
      'code',p_code,'is_active',coalesce(p_is_active,true),
      'trial_days',p_trial_days,'trial_price_paise',p_trial_price_paise,
      'enabled_apps',p_features->'enabled_apps'
    ));
  return v_id;
end;
$$;
revoke all on function public.save_subscription_plan(uuid,uuid,text,text,text,integer,integer,integer,integer,integer,integer,jsonb,boolean) from public,anon,authenticated;
grant execute on function public.save_subscription_plan(uuid,uuid,text,text,text,integer,integer,integer,integer,integer,integer,jsonb,boolean) to service_role;

-- This is the only path that can create a trialing restaurant subscription.
-- The Super Admin confirms a payment reference after verifying the receipt.
create or replace function public.start_paid_restaurant_trial(
  p_actor_user_id uuid,
  p_restaurant_id uuid,
  p_plan_id uuid,
  p_payment_reference text,
  p_amount_paise integer
)
returns uuid
language plpgsql security definer set search_path = ''
as $$
declare
  v_plan public.subscription_plans%rowtype;
  v_subscription_id uuid;
  v_reference text := trim(coalesce(p_payment_reference,''));
begin
  if auth.role() <> 'service_role' then
    raise exception 'Trusted service required' using errcode='42501';
  end if;
  if p_actor_user_id is null or not exists (
    select 1 from public.platform_admins
     where user_id=p_actor_user_id and status='active'
  ) then
    raise exception 'Active platform administrator required' using errcode='42501';
  end if;
  if char_length(v_reference) not between 6 and 120 then
    raise exception 'A verified payment reference is required' using errcode='22023';
  end if;
  select * into v_plan from public.subscription_plans
   where id=p_plan_id and is_active for update;
  if not found or v_plan.trial_days < 1 or v_plan.trial_price_paise < 1 then
    raise exception 'Plan does not offer a paid trial' using errcode='22023';
  end if;
  if p_amount_paise is distinct from v_plan.trial_price_paise then
    raise exception 'Paid trial amount does not match the configured plan fee' using errcode='22023';
  end if;
  if not exists(select 1 from public.restaurants where id=p_restaurant_id) then
    raise exception 'Restaurant not found' using errcode='P0002';
  end if;
  if exists (
    select 1 from public.restaurant_subscriptions
     where restaurant_id=p_restaurant_id and status in ('active','trialing','past_due')
  ) then
    raise exception 'Restaurant already has an active subscription or trial' using errcode='23505';
  end if;

  insert into public.subscription_payment_receipts(
    restaurant_id,plan_id,purpose,amount_paise,provider,
    provider_payment_reference,verified_by
  ) values (
    p_restaurant_id,p_plan_id,'paid_trial',p_amount_paise,
    'manual_verified',v_reference,p_actor_user_id
  );

  insert into public.restaurant_subscriptions(
    restaurant_id,plan_id,status,trial_started_at,trial_ends_at,
    trial_payment_reference,trial_fee_paise,trial_paid_at
  ) values (
    p_restaurant_id,p_plan_id,'trialing',now(),
    now()+make_interval(days=>v_plan.trial_days),
    v_reference,p_amount_paise,now()
  )
  on conflict(restaurant_id) do update set
    plan_id=excluded.plan_id,status='trialing',
    trial_started_at=now(),trial_ends_at=excluded.trial_ends_at,
    trial_payment_reference=excluded.trial_payment_reference,
    trial_fee_paise=excluded.trial_fee_paise,trial_paid_at=now(),
    current_period_starts_at=null,current_period_ends_at=null,
    cancelled_at=null,updated_at=now()
  returning id into v_subscription_id;

  insert into public.platform_audit_events(actor_user_id,action,target_type,target_id,details)
  values(p_actor_user_id,'paid_trial_started','restaurant_subscription',v_subscription_id::text,
    jsonb_build_object('restaurant_id',p_restaurant_id,'plan_id',p_plan_id,
      'payment_reference',v_reference,'amount_paise',p_amount_paise,
      'trial_days',v_plan.trial_days));
  return v_subscription_id;
end;
$$;
revoke all on function public.start_paid_restaurant_trial(uuid,uuid,uuid,text,integer) from public,anon,authenticated;
grant execute on function public.start_paid_restaurant_trial(uuid,uuid,uuid,text,integer) to service_role;

commit;
