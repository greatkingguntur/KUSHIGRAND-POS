-- Founder owner account: subscription-free entitlement for this verified owner only.
-- This does not grant platform-admin privileges or bypass restaurant approval.
begin;

create or replace function public.restaurant_is_subscription_exempt(p_restaurant_id uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select exists (
    select 1
      from public.restaurant_memberships m
      join auth.users u on u.id=m.user_id
     where m.restaurant_id=p_restaurant_id
       and m.role='owner'
       and m.status='active'
       and lower(coalesce(u.email,''))='yashvelamala@gmail.com'
       and u.email_confirmed_at is not null
  );
$$;
revoke all on function public.restaurant_is_subscription_exempt(uuid) from public, anon;
grant execute on function public.restaurant_is_subscription_exempt(uuid) to authenticated, service_role;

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
    select 1 from public.restaurants r
     where r.id=p_restaurant_id
       and r.status='active'
       and public.restaurant_is_subscription_exempt(r.id)
  ) or exists (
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

commit;
