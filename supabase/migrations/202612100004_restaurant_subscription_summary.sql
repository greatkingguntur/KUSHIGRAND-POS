-- Read-only subscription summary for the authenticated restaurant member.
-- The underlying subscription and plan tables remain inaccessible to client roles.
begin;

create or replace function public.get_restaurant_subscription_summary(p_restaurant_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_subscription public.restaurant_subscriptions%rowtype;
  v_plan public.subscription_plans%rowtype;
  v_end timestamptz;
  v_days integer;
  v_status text;
begin
  if auth.uid() is null then
    raise exception 'Authentication required' using errcode = '28000';
  end if;

  if not exists (
    select 1
      from public.restaurant_memberships m
      join public.restaurants r on r.id = m.restaurant_id
     where m.restaurant_id = p_restaurant_id
       and m.user_id = (select auth.uid())
       and m.status = 'active'
       and r.status = 'active'
  ) then
    raise exception 'Active restaurant membership required' using errcode = '42501';
  end if;

  select * into v_subscription
    from public.restaurant_subscriptions
   where restaurant_id = p_restaurant_id;

  if not found then
    return jsonb_build_object(
      'plan_name', 'Free Plan',
      'plan_code', 'free',
      'status', 'active',
      'access_type', 'free',
      'activated_at', null,
      'expires_at', null,
      'days_remaining', null,
      'no_expiry', true,
      'message', 'Your Funtastik POS workspace has free access with no expiry.'
    );
  end if;

  select * into v_plan
    from public.subscription_plans
   where id = v_subscription.plan_id;

  v_end := coalesce(v_subscription.trial_ends_at, v_subscription.current_period_ends_at, v_subscription.grace_ends_at);
  v_days := case
    when v_end is null then null
    else greatest(0, ceil(extract(epoch from (v_end - now())) / 86400.0)::integer)
  end;
  v_status := case
    when v_end is not null and v_end <= now() and v_subscription.status in ('trialing','active','past_due') then 'expired'
    else v_subscription.status
  end;

  return jsonb_build_object(
    'plan_name', coalesce(v_plan.name, 'Subscription plan'),
    'plan_code', coalesce(v_plan.code, 'unknown'),
    'status', v_status,
    'access_type', case when v_subscription.status = 'trialing' then 'trial' else 'subscription' end,
    'activated_at', coalesce(v_subscription.trial_started_at, v_subscription.current_period_starts_at, v_subscription.created_at),
    'expires_at', v_end,
    'days_remaining', v_days,
    'no_expiry', v_end is null,
    'billing_period', case
      when v_subscription.trial_ends_at is not null then 'trial'
      when v_subscription.current_period_starts_at is not null and v_subscription.current_period_ends_at - v_subscription.current_period_starts_at > interval '32 days' then 'annual'
      when v_subscription.current_period_starts_at is not null then 'monthly'
      else null
    end,
    'message', case
      when v_end is null then 'Your plan has no recorded expiry date.'
      when v_end <= now() then 'This subscription period has ended.'
      else 'Your subscription is active for the remaining period.'
    end
  );
end;
$$;

revoke all on function public.get_restaurant_subscription_summary(uuid) from public, anon;
grant execute on function public.get_restaurant_subscription_summary(uuid) to authenticated, service_role;

commit;
