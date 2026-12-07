-- Free 3-day trial is a product entitlement, never a Razorpay purchase.
begin;

alter table public.subscription_plans
  drop constraint if exists subscription_plans_paid_trial_check;

alter table public.restaurant_subscriptions
  drop constraint if exists restaurant_subscriptions_paid_trial_check;

-- Keep active plan catalogue values aligned with the advertised free trial.
update public.subscription_plans
   set trial_days = 3,
       trial_price_paise = 0,
       updated_at = now()
 where is_active = true;

commit;
