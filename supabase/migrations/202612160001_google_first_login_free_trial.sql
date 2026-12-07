-- Start the free, full-featured 3-day trial on the first authenticated dashboard visit.
-- The account-level record prevents repeated logins or additional restaurants from
-- restarting the trial.
begin;

create table if not exists public.account_trials (
  user_id uuid primary key references auth.users(id) on delete cascade,
  restaurant_id uuid unique references public.restaurants(id) on delete set null,
  started_at timestamptz not null,
  ends_at timestamptz not null,
  created_at timestamptz not null default now(),
  check (ends_at > started_at)
);

alter table public.account_trials enable row level security;
revoke all on public.account_trials from public, anon, authenticated;
grant select, insert, update, delete on public.account_trials to service_role;

-- Preserve trial history already created for an owner; these users must not
-- receive a fresh three-day period after this migration.
insert into public.account_trials(user_id, restaurant_id, started_at, ends_at)
select distinct on (m.user_id)
       m.user_id, s.restaurant_id, s.trial_started_at, s.trial_ends_at
  from public.restaurant_memberships m
  join public.restaurant_subscriptions s on s.restaurant_id = m.restaurant_id
 where m.role = 'owner'
   and s.trial_started_at is not null
   and s.trial_ends_at is not null
 order by m.user_id, s.trial_started_at asc
on conflict (user_id) do nothing;

create or replace function public.provision_first_login_trial(
  p_user_id uuid,
  p_restaurant_name text default 'My Restaurant'
)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_restaurant_id uuid;
  v_plan_id uuid;
  v_started_at timestamptz := now();
  v_trial_started_at timestamptz;
  v_trial_ends_at timestamptz;
  v_existing_trial boolean := false;
  v_restaurant_name text := trim(coalesce(p_restaurant_name, 'My Restaurant'));
begin
  if auth.role() <> 'service_role' then
    raise exception 'Trusted service required' using errcode = '42501';
  end if;
  if p_user_id is null or not exists (select 1 from auth.users where id = p_user_id) then
    raise exception 'Authenticated account not found' using errcode = '22023';
  end if;

  perform pg_advisory_xact_lock(hashtextextended(p_user_id::text, 0));

  select restaurant_id, started_at, ends_at
    into v_restaurant_id, v_trial_started_at, v_trial_ends_at
    from public.account_trials
   where user_id = p_user_id
   for update;
  if found then
    if v_restaurant_id is not null then
      return v_restaurant_id;
    end if;
    -- A deleted workspace must not block account cleanup or restart the trial.
    -- Recreate its workspace with the original trial dates and remaining time.
    v_existing_trial := true;
    v_started_at := v_trial_started_at;
  end if;

  if v_restaurant_name !~ '^[[:print:]]{2,120}$' then
    v_restaurant_name := 'My Restaurant';
  end if;

  select id into v_plan_id
    from public.subscription_plans
   where is_active = true
   order by monthly_price_paise asc, created_at asc
   limit 1;
  if v_plan_id is null then
    raise exception 'No active subscription plan is available' using errcode = 'P0002';
  end if;

  insert into public.restaurants(name, timezone, currency_code, created_by)
  values (v_restaurant_name, 'Asia/Kolkata', 'INR', p_user_id)
  returning id into v_restaurant_id;

  insert into public.restaurant_memberships(restaurant_id, user_id, role, status)
  values (v_restaurant_id, p_user_id, 'owner', 'active');

  if v_existing_trial then
    if v_trial_ends_at > now() then
      insert into public.restaurant_subscriptions(
        restaurant_id, plan_id, status, trial_started_at, trial_ends_at
      ) values (
        v_restaurant_id, v_plan_id, 'trialing', v_trial_started_at, v_trial_ends_at
      );
    end if;
    update public.account_trials
       set restaurant_id = v_restaurant_id
     where user_id = p_user_id;
  else
    v_trial_ends_at := v_started_at + interval '3 days';
    insert into public.restaurant_subscriptions(
      restaurant_id, plan_id, status, trial_started_at, trial_ends_at
    ) values (
      v_restaurant_id, v_plan_id, 'trialing', v_started_at, v_trial_ends_at
    );
    insert into public.account_trials(user_id, restaurant_id, started_at, ends_at)
    values (p_user_id, v_restaurant_id, v_started_at, v_trial_ends_at);
  end if;

  insert into public.audit_events(restaurant_id, actor_user_id, action, entity_type, entity_id, details)
  values (
    v_restaurant_id, p_user_id,
    case when v_existing_trial then 'trial_workspace_recreated' else 'free_trial_started' end,
    'restaurant', v_restaurant_id::text,
    jsonb_build_object('trial_days', 3, 'started_at', v_started_at, 'ends_at', v_trial_ends_at)
  );

  return v_restaurant_id;
end;
$$;

revoke all on function public.provision_first_login_trial(uuid, text) from public, anon, authenticated;
grant execute on function public.provision_first_login_trial(uuid, text) to service_role;

-- Apply subscription expiry to all tenant-scoped reads and role-guarded
-- operations, not only device registration or cloud sync. The dashboard and
-- checkout Edge Functions use service-role membership lookups so owners can
-- still view plans and pay after expiry.
create or replace function public.is_restaurant_member(p_restaurant_id uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select exists (
    select 1
      from public.restaurant_memberships m
      join public.restaurants r on r.id = m.restaurant_id
      join public.restaurant_subscriptions s on s.restaurant_id = r.id
     where m.restaurant_id = p_restaurant_id
       and m.user_id = (select auth.uid())
       and m.status = 'active'
       and r.status = 'active'
       and (
         (s.status = 'trialing' and s.trial_ends_at is not null and s.trial_ends_at > now())
         or
         (s.status = 'active' and (s.current_period_ends_at is null or s.current_period_ends_at > now()))
       )
  );
$$;
revoke all on function public.is_restaurant_member(uuid) from public, anon;
grant execute on function public.is_restaurant_member(uuid) to authenticated, service_role;

create or replace function public.has_restaurant_role(
  p_restaurant_id uuid,
  p_roles text[]
)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select exists (
    select 1
      from public.restaurant_memberships m
      join public.restaurants r on r.id = m.restaurant_id
      join public.restaurant_subscriptions s on s.restaurant_id = r.id
     where m.restaurant_id = p_restaurant_id
       and m.user_id = (select auth.uid())
       and m.status = 'active'
       and m.role = any(p_roles)
       and r.status = 'active'
       and (
         (s.status = 'trialing' and s.trial_ends_at is not null and s.trial_ends_at > now())
         or
         (s.status = 'active' and (s.current_period_ends_at is null or s.current_period_ends_at > now()))
       )
  );
$$;
revoke all on function public.has_restaurant_role(uuid, text[]) from public, anon;
grant execute on function public.has_restaurant_role(uuid, text[]) to authenticated, service_role;

-- A live trial grants all four POS applications regardless of the eventual
-- paid plan's app list. Once the trial expires, the normal plan entitlements
-- apply and no POS application is granted by this trial clause.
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
       and lower(trim(coalesce(p_app_role, ''))) in ('master', 'billing', 'waiter', 'kitchen')
       and (
         (s.status = 'trialing' and s.trial_ends_at is not null and s.trial_ends_at > now())
         or
         (s.status = 'active' and p.is_active = true
           and (s.current_period_ends_at is null or s.current_period_ends_at > now())
           and jsonb_typeof(p.features->'enabled_apps') = 'array'
           and (p.features->'enabled_apps') ? lower(trim(coalesce(p_app_role, ''))))
       )
  );
$$;

revoke all on function public.restaurant_has_app_entitlement(uuid, text) from public, anon;
grant execute on function public.restaurant_has_app_entitlement(uuid, text) to authenticated, service_role;

commit;
