-- Razorpay UPI subscription checkout and post-payment review.
begin;

alter table public.subscription_payment_receipts
  add column if not exists review_status text not null default 'pending'
    check (review_status in ('pending','verified','flagged')),
  add column if not exists reviewed_by uuid references auth.users(id) on delete set null,
  add column if not exists reviewed_at timestamptz,
  add column if not exists review_notes text;

create table if not exists public.razorpay_subscription_orders (
  id uuid primary key default gen_random_uuid(),
  restaurant_id uuid not null references public.restaurants(id) on delete restrict,
  plan_id uuid not null references public.subscription_plans(id) on delete restrict,
  billing_period text not null check (billing_period in ('monthly','annual')),
  amount_paise integer not null check (amount_paise > 0),
  currency text not null default 'INR' check (currency = 'INR'),
  razorpay_order_id text unique,
  razorpay_payment_id text unique,
  status text not null default 'creating'
    check (status in ('creating','created','captured','failed','refunded')),
  created_by uuid not null references auth.users(id) on delete restrict,
  activated_subscription_id uuid references public.restaurant_subscriptions(id) on delete set null,
  paid_at timestamptz,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
create index if not exists razorpay_subscription_orders_restaurant_idx
  on public.razorpay_subscription_orders(restaurant_id,created_at desc);
alter table public.razorpay_subscription_orders enable row level security;
revoke all on public.razorpay_subscription_orders from public,anon,authenticated;
grant select,insert,update,delete on public.razorpay_subscription_orders to service_role;

create table if not exists public.razorpay_subscription_webhook_events (
  event_id text primary key,
  event_type text not null,
  payload jsonb not null,
  processed_at timestamptz,
  processing_error text,
  created_at timestamptz not null default now()
);
alter table public.razorpay_subscription_webhook_events enable row level security;
revoke all on public.razorpay_subscription_webhook_events from public,anon,authenticated;
grant select,insert,update,delete on public.razorpay_subscription_webhook_events to service_role;

create or replace function public.activate_razorpay_subscription(
  p_order_id text,
  p_payment_id text,
  p_amount_paise integer,
  p_currency text
)
returns uuid
language plpgsql security definer set search_path = ''
as $$
declare
  v_order public.razorpay_subscription_orders%rowtype;
  v_plan public.subscription_plans%rowtype;
  v_subscription_id uuid;
  v_start timestamptz := now();
  v_end timestamptz;
begin
  if auth.role() <> 'service_role' then
    raise exception 'Trusted service required' using errcode='42501';
  end if;
  select * into v_order from public.razorpay_subscription_orders
   where razorpay_order_id=p_order_id for update;
  if not found then raise exception 'Subscription payment order not found' using errcode='P0002'; end if;
  if v_order.amount_paise <> p_amount_paise or v_order.currency <> p_currency or p_currency <> 'INR' then
    raise exception 'Payment amount or currency mismatch' using errcode='22023';
  end if;
  if v_order.status='captured' then
    if v_order.razorpay_payment_id <> p_payment_id then
      raise exception 'Order already captured by a different payment' using errcode='23505';
    end if;
    return v_order.activated_subscription_id;
  end if;
  if v_order.status not in ('created','captured') then
    raise exception 'Subscription payment order is not payable' using errcode='22023';
  end if;
  select * into v_plan from public.subscription_plans
   where id=v_order.plan_id and is_active for update;
  if not found then raise exception 'Subscription plan is unavailable' using errcode='22023'; end if;
  if v_order.amount_paise <> (case when v_order.billing_period='monthly'
      then v_plan.monthly_price_paise else v_plan.annual_price_paise end) then
    raise exception 'Plan price changed after order creation' using errcode='22023';
  end if;
  v_end := case when v_order.billing_period='monthly'
    then v_start + interval '1 month' else v_start + interval '1 year' end;

  insert into public.subscription_payment_receipts(
    restaurant_id,plan_id,purpose,amount_paise,currency,provider,
    provider_payment_reference,status,review_status
  ) values (
    v_order.restaurant_id,v_order.plan_id,'subscription',v_order.amount_paise,
    'INR','razorpay',p_payment_id,'verified','pending'
  );

  insert into public.restaurant_subscriptions(
    restaurant_id,plan_id,status,current_period_starts_at,current_period_ends_at,
    trial_started_at,trial_ends_at,cancelled_at,grace_ends_at
  ) values (
    v_order.restaurant_id,v_order.plan_id,'active',v_start,v_end,
    null,null,null,null
  )
  on conflict(restaurant_id) do update set
    plan_id=excluded.plan_id,status='active',
    current_period_starts_at=excluded.current_period_starts_at,
    current_period_ends_at=excluded.current_period_ends_at,
    trial_started_at=null,trial_ends_at=null,cancelled_at=null,
    grace_ends_at=null,updated_at=now()
  returning id into v_subscription_id;

  update public.razorpay_subscription_orders set
    status='captured',razorpay_payment_id=p_payment_id,
    activated_subscription_id=v_subscription_id,paid_at=now(),updated_at=now()
   where id=v_order.id;

  insert into public.platform_audit_events(actor_user_id,action,target_type,target_id,details)
  values(v_order.created_by,'subscription_activated_after_razorpay_payment',
    'restaurant_subscription',v_subscription_id::text,
    jsonb_build_object('restaurant_id',v_order.restaurant_id,'plan_id',v_order.plan_id,
      'payment_id',p_payment_id,'order_id',p_order_id,'amount_paise',p_amount_paise,
      'currency','INR','review_status','pending'));
  return v_subscription_id;
end;
$$;
revoke all on function public.activate_razorpay_subscription(text,text,integer,text) from public,anon,authenticated;
grant execute on function public.activate_razorpay_subscription(text,text,integer,text) to service_role;

commit;
