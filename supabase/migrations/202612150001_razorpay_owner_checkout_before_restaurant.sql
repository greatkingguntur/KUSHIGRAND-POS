-- Owner checkout can be completed before a restaurant profile exists.
begin;

create table if not exists public.razorpay_owner_checkouts (
  id uuid primary key default gen_random_uuid(),
  owner_user_id uuid not null references auth.users(id) on delete restrict,
  plan_id uuid not null references public.subscription_plans(id) on delete restrict,
  billing_period text not null check (billing_period in ('trial','monthly','annual')),
  amount_paise integer not null check (amount_paise > 0),
  currency text not null default 'INR' check (currency='INR'),
  razorpay_order_id text unique,
  razorpay_payment_id text unique,
  status text not null default 'creating'
    check (status in ('creating','created','paid','completed','failed')),
  restaurant_id uuid references public.restaurants(id) on delete restrict,
  activated_subscription_id uuid references public.restaurant_subscriptions(id) on delete set null,
  paid_at timestamptz,
  completed_at timestamptz,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
create index if not exists razorpay_owner_checkouts_owner_idx
  on public.razorpay_owner_checkouts(owner_user_id,created_at desc);
alter table public.razorpay_owner_checkouts enable row level security;
revoke all on public.razorpay_owner_checkouts from public,anon,authenticated;
grant select,insert,update,delete on public.razorpay_owner_checkouts to service_role;

create or replace function public.complete_razorpay_owner_checkout(
  p_checkout_id uuid,
  p_owner_user_id uuid,
  p_restaurant_id uuid
)
returns uuid
language plpgsql security definer set search_path=''
as $$
declare
  v_checkout public.razorpay_owner_checkouts%rowtype;
  v_plan public.subscription_plans%rowtype;
  v_subscription_id uuid;
  v_now timestamptz := now();
begin
  if auth.role()<>'service_role' then
    raise exception 'Trusted service required' using errcode='42501';
  end if;
  select * into v_checkout from public.razorpay_owner_checkouts
   where id=p_checkout_id and owner_user_id=p_owner_user_id for update;
  if not found then raise exception 'Paid owner checkout not found' using errcode='P0002'; end if;
  if v_checkout.status='completed' then
    if v_checkout.restaurant_id<>p_restaurant_id then
      raise exception 'Checkout already linked to another restaurant' using errcode='23505';
    end if;
    return v_checkout.activated_subscription_id;
  end if;
  if v_checkout.status<>'paid' or v_checkout.razorpay_payment_id is null then
    raise exception 'Verified payment is required before restaurant setup' using errcode='22023';
  end if;
  if not exists(
    select 1 from public.restaurant_memberships
     where restaurant_id=p_restaurant_id and user_id=p_owner_user_id
       and role='owner' and status='active'
  ) then raise exception 'Restaurant owner membership required' using errcode='42501'; end if;
  select * into v_plan from public.subscription_plans
   where id=v_checkout.plan_id and is_active for update;
  if not found then raise exception 'Subscription plan is unavailable' using errcode='22023'; end if;
  if exists(select 1 from public.restaurant_subscriptions
     where restaurant_id=p_restaurant_id and status in ('active','trialing','past_due')) then
    raise exception 'Restaurant already has an active subscription' using errcode='23505';
  end if;

  insert into public.subscription_payment_receipts(
    restaurant_id,plan_id,purpose,amount_paise,currency,provider,
    provider_payment_reference,status,review_status
  ) values (
    p_restaurant_id,v_plan.id,
    case when v_checkout.billing_period='trial' then 'paid_trial' else 'subscription' end,
    v_checkout.amount_paise,'INR','razorpay',v_checkout.razorpay_payment_id,'verified','pending'
  );

  if v_checkout.billing_period='trial' then
    if v_plan.trial_days<1 or v_plan.trial_price_paise<>v_checkout.amount_paise then
      raise exception 'Paid trial price or eligibility changed' using errcode='22023';
    end if;
    insert into public.restaurant_subscriptions(
      restaurant_id,plan_id,status,trial_started_at,trial_ends_at,
      trial_payment_reference,trial_fee_paise,trial_paid_at
    ) values (
      p_restaurant_id,v_plan.id,'trialing',v_now,
      v_now+make_interval(days=>v_plan.trial_days),
      v_checkout.razorpay_payment_id,v_checkout.amount_paise,v_now
    ) returning id into v_subscription_id;
  else
    if v_checkout.amount_paise<>(case when v_checkout.billing_period='monthly'
      then v_plan.monthly_price_paise else v_plan.annual_price_paise end) then
      raise exception 'Subscription price changed after payment' using errcode='22023';
    end if;
    insert into public.restaurant_subscriptions(
      restaurant_id,plan_id,status,current_period_starts_at,current_period_ends_at
    ) values (
      p_restaurant_id,v_plan.id,'active',v_now,
      case when v_checkout.billing_period='monthly' then v_now+interval '1 month'
        else v_now+interval '1 year' end
    ) returning id into v_subscription_id;
  end if;

  update public.razorpay_owner_checkouts set status='completed',
    restaurant_id=p_restaurant_id,activated_subscription_id=v_subscription_id,
    completed_at=v_now,updated_at=v_now where id=v_checkout.id;
  insert into public.platform_audit_events(actor_user_id,action,target_type,target_id,details)
  values(p_owner_user_id,'owner_checkout_completed','restaurant_subscription',
    v_subscription_id::text,jsonb_build_object('restaurant_id',p_restaurant_id,
      'plan_id',v_plan.id,'payment_id',v_checkout.razorpay_payment_id,
      'checkout_id',v_checkout.id,'billing_period',v_checkout.billing_period));
  return v_subscription_id;
end;
$$;
revoke all on function public.complete_razorpay_owner_checkout(uuid,uuid,uuid) from public,anon,authenticated;
grant execute on function public.complete_razorpay_owner_checkout(uuid,uuid,uuid) to service_role;
commit;
