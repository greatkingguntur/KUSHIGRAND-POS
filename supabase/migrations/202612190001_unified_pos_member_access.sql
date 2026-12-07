-- Unified POS access: membership controls tenant isolation; staff role labels do not
-- restrict access to Master, Billing, Waiter, or Kitchen POS features.
-- Restaurant ownership remains tied to the Google-authenticated owner account.
begin;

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
  select public.is_restaurant_member(p_restaurant_id);
$$;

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
  select public.is_restaurant_member(p_restaurant_id)
     and lower(trim(coalesce(p_app_role, ''))) in ('master', 'billing', 'waiter', 'kitchen');
$$;

revoke all on function public.has_restaurant_role(uuid, text[]) from public, anon;
grant execute on function public.has_restaurant_role(uuid, text[]) to authenticated, service_role;
revoke all on function public.restaurant_has_app_entitlement(uuid, text) from public, anon;
grant execute on function public.restaurant_has_app_entitlement(uuid, text) to authenticated, service_role;

-- A Google-authenticated owner account owns one restaurant profile.
-- Staff memberships in other restaurants remain independent.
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
  v_name text := trim(coalesce(p_name, ''));
  v_timezone text := trim(coalesce(p_timezone, 'Asia/Kolkata'));
  v_currency text := upper(trim(coalesce(p_currency_code, 'INR')));
begin
  if v_user_id is null then
    raise exception 'Authentication required' using errcode = '28000';
  end if;
  perform pg_advisory_xact_lock(hashtextextended(v_user_id::text, 0));
  if exists (
    select 1 from public.restaurant_memberships
     where user_id = v_user_id and role = 'owner' and status = 'active'
  ) then
    raise exception 'This Google account already owns a restaurant profile' using errcode = '23505';
  end if;
  if char_length(v_name) < 2 or char_length(v_name) > 120 then
    raise exception 'Restaurant name must contain 2 to 120 characters' using errcode = '22023';
  end if;
  if char_length(v_timezone) < 1 or char_length(v_timezone) > 80 then
    raise exception 'Invalid timezone' using errcode = '22023';
  end if;
  if v_currency !~ '^[A-Z]{3}$' then
    raise exception 'Currency must be a three-letter ISO code' using errcode = '22023';
  end if;

  insert into public.restaurants(name, timezone, currency_code, created_by)
  values (v_name, v_timezone, v_currency, v_user_id)
  returning id into v_restaurant_id;

  insert into public.restaurant_memberships(restaurant_id, user_id, role, status)
  values (v_restaurant_id, v_user_id, 'owner', 'active');

  insert into public.audit_events(restaurant_id, actor_user_id, action, entity_type, entity_id)
  values (v_restaurant_id, v_user_id, 'restaurant_created', 'restaurant', v_restaurant_id::text);

  return v_restaurant_id;
end;
$$;

revoke all on function public.create_restaurant(text, text, text) from public, anon;
grant execute on function public.create_restaurant(text, text, text) to authenticated;

commit;
