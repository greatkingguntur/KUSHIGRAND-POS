-- Align the subscription plan schema with the public pricing API and paid-trial policy.
-- The website reads trial_price_paise for each active plan; keep the configured
-- paid trial at INR 39 (3900 paise) for existing and newly-created plans.
begin;

alter table public.subscription_plans
  add column if not exists trial_price_paise integer;

update public.subscription_plans
   set trial_price_paise = 3900
 where trial_price_paise is null;

alter table public.subscription_plans
  alter column trial_price_paise set default 3900,
  alter column trial_price_paise set not null;

do $$
begin
  if not exists (
    select 1
      from pg_constraint
     where conrelid = 'public.subscription_plans'::regclass
       and conname = 'subscription_plans_trial_price_paise_nonnegative'
  ) then
    alter table public.subscription_plans
      add constraint subscription_plans_trial_price_paise_nonnegative
      check (trial_price_paise >= 0);
  end if;
end;
$$;

commit;
