-- Reapply the free 3-day trial policy after historical paid-trial pricing migrations.
-- Keep this as a forward migration; never rewrite migrations already applied elsewhere.
begin;

alter table public.subscription_plans
  alter column trial_price_paise set default 0;

update public.subscription_plans
   set trial_days = 3,
       trial_price_paise = 0,
       updated_at = now()
 where is_active = true;

commit;
