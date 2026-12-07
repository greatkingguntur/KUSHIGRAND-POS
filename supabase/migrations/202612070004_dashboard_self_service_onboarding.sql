-- Self-service restaurant onboarding, one-time free 3-day trial, and owner-managed profile settings.
-- Trial is provisioned atomically with the first restaurant created by an account.
begin;

create or replace function public.create_restaurant(
  p_name text,
  p_timezone text default 'Asia/Kolkata',
  p_currency_code text default 'INR'
)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_user_id uuid := (select auth.uid());
  v_restaurant_id uuid;
  v_plan_id uuid;
  v_has_prior_trial boolean;
  v_name text := trim(coalesce(p_name, ''));
  v_timezone text := trim(coalesce(p_timezone, 'Asia/Kolkata'));
  v_currency text := upper(trim(coalesce(p_currency_code, 'INR')));
begin
  if v_user_id is null then
    raise exception 'Authentication required' using errcode = '28000';
  end if;

  -- Serialize restaurant creation per account so concurrent requests cannot
  -- accidentally grant more than one free trial.
  perform 1 from auth.users where id = v_user_id for update;

  if char_length(v_name) < 2 or char_length(v_name) > 120 then
    raise exception 'Restaurant name must contain 2 to 120 characters' using errcode = '22023';
  end if;
  if char_length(v_timezone) < 1 or char_length(v_timezone) > 80 then
    raise exception 'Invalid timezone' using errcode = '22023';
  end if;
  if v_currency !~ '^[A-Z]{3}$' then
    raise exception 'Currency must be a three-letter ISO code' using errcode = '22023';
  end if;

  select exists (
    select 1
      from public.restaurants r
      join public.restaurant_subscriptions s on s.restaurant_id = r.id
     where r.created_by = v_user_id
       and s.trial_started_at is not null
  ) into v_has_prior_trial;

  if not v_has_prior_trial then
    select id into v_plan_id
      from public.subscription_plans
     where is_active = true
     order by monthly_price_paise, created_at
     limit 1;
    if v_plan_id is null then
      raise exception 'No active subscription plan is available' using errcode = 'P0002';
    end if;
  end if;

  insert into public.restaurants(name, timezone, currency_code, created_by)
  values (v_name, v_timezone, v_currency, v_user_id)
  returning id into v_restaurant_id;

  insert into public.restaurant_memberships(restaurant_id, user_id, role, status)
  values (v_restaurant_id, v_user_id, 'owner', 'active');

  if not v_has_prior_trial then
    insert into public.restaurant_subscriptions(
      restaurant_id, plan_id, status, trial_started_at, trial_ends_at
    ) values (
      v_restaurant_id, v_plan_id, 'trialing', now(), now() + interval '3 days'
    );
  end if;

  insert into public.audit_events(restaurant_id, actor_user_id, action, entity_type, entity_id)
  values (v_restaurant_id, v_user_id, 'restaurant_created', 'restaurant', v_restaurant_id::text);

  return v_restaurant_id;
end;
$$;

revoke all on function public.create_restaurant(text, text, text) from public, anon;
grant execute on function public.create_restaurant(text, text, text) to authenticated;

create or replace function public.update_restaurant_profile(
  p_restaurant_id uuid,
  p_name text,
  p_timezone text,
  p_currency_code text
)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_user_id uuid := (select auth.uid());
  v_name text := trim(coalesce(p_name, ''));
  v_timezone text := trim(coalesce(p_timezone, ''));
  v_currency text := upper(trim(coalesce(p_currency_code, '')));
begin
  if v_user_id is null then
    raise exception 'Authentication required' using errcode = '28000';
  end if;
  if char_length(v_name) not between 2 and 120 then
    raise exception 'Restaurant name must contain 2 to 120 characters' using errcode = '22023';
  end if;
  if char_length(v_timezone) not between 1 and 80 then
    raise exception 'Invalid timezone' using errcode = '22023';
  end if;
  if v_currency !~ '^[A-Z]{3}$' then
    raise exception 'Currency must be a three-letter ISO code' using errcode = '22023';
  end if;
  if not public.has_restaurant_role(p_restaurant_id, array['owner', 'manager']) then
    raise exception 'Only an active owner or manager can update restaurant settings' using errcode = '42501';
  end if;

  update public.restaurants
     set name = v_name,
         timezone = v_timezone,
         currency_code = v_currency,
         updated_at = now()
   where id = p_restaurant_id
     and status = 'active';

  if not found then
    raise exception 'Restaurant not found or not active' using errcode = 'P0002';
  end if;

  insert into public.audit_events(restaurant_id, actor_user_id, action, entity_type, entity_id)
  values (p_restaurant_id, v_user_id, 'restaurant_profile_updated', 'restaurant', p_restaurant_id::text);
end;
$$;

revoke all on function public.update_restaurant_profile(uuid, text, text, text) from public, anon;
grant execute on function public.update_restaurant_profile(uuid, text, text, text) to authenticated;

commit;
