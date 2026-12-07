-- Funtastik is a free product: provision a private workspace without a trial,
-- subscription, plan, or online payment requirement.
begin;

create or replace function public.provision_free_restaurant_workspace(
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
  v_name text := trim(coalesce(p_restaurant_name, 'My Restaurant'));
begin
  if auth.role() <> 'service_role' then
    raise exception 'Trusted service required' using errcode = '42501';
  end if;
  if p_user_id is null or not exists (select 1 from auth.users where id = p_user_id) then
    raise exception 'Authenticated account not found' using errcode = '22023';
  end if;

  perform pg_advisory_xact_lock(hashtextextended(p_user_id::text, 0));

  select m.restaurant_id into v_restaurant_id
    from public.restaurant_memberships m
   where m.user_id = p_user_id and m.role = 'owner' and m.status = 'active'
   order by m.created_at asc
   limit 1;
  if v_restaurant_id is not null then
    return v_restaurant_id;
  end if;

  if v_name !~ '^[[:print:]]{2,120}$' then
    v_name := 'My Restaurant';
  end if;

  insert into public.restaurants(name, timezone, currency_code, created_by)
  values (v_name, 'Asia/Kolkata', 'INR', p_user_id)
  returning id into v_restaurant_id;

  insert into public.restaurant_memberships(restaurant_id, user_id, role, status)
  values (v_restaurant_id, p_user_id, 'owner', 'active');

  return v_restaurant_id;
end;
$$;

revoke all on function public.provision_free_restaurant_workspace(uuid,text) from public, anon, authenticated;
grant execute on function public.provision_free_restaurant_workspace(uuid,text) to service_role;

-- Tenant access depends on active membership and restaurant status only.
-- It must never expire because a trial ended or a subscription was unpaid.
create or replace function public.is_restaurant_member(p_restaurant_id uuid)
returns boolean
language sql stable security definer set search_path = ''
as $$
  select exists (
    select 1
      from public.restaurant_memberships m
      join public.restaurants r on r.id = m.restaurant_id
     where m.restaurant_id = p_restaurant_id
       and m.user_id = (select auth.uid())
       and m.status = 'active'
       and r.status = 'active'
  );
$$;
revoke all on function public.is_restaurant_member(uuid) from public, anon;
grant execute on function public.is_restaurant_member(uuid) to authenticated, service_role;

create or replace function public.has_restaurant_role(p_restaurant_id uuid,p_roles text[])
returns boolean
language sql stable security definer set search_path = ''
as $$
  select exists (
    select 1
      from public.restaurant_memberships m
      join public.restaurants r on r.id = m.restaurant_id
     where m.restaurant_id = p_restaurant_id
       and m.user_id = (select auth.uid())
       and m.status = 'active'
       and m.role = any(p_roles)
       and r.status = 'active'
  );
$$;
revoke all on function public.has_restaurant_role(uuid,text[]) from public, anon;
grant execute on function public.has_restaurant_role(uuid,text[]) to authenticated, service_role;

create or replace function public.restaurant_has_app_entitlement(p_restaurant_id uuid,p_app_role text)
returns boolean
language sql stable security definer set search_path = ''
as $$
  select exists (
    select 1
      from public.restaurants r
     where r.id = p_restaurant_id
       and r.status = 'active'
       and lower(trim(coalesce(p_app_role,''))) in ('master','billing','waiter','kitchen')
  );
$$;
revoke all on function public.restaurant_has_app_entitlement(uuid,text) from public, anon;
grant execute on function public.restaurant_has_app_entitlement(uuid,text) to authenticated, service_role;

-- Remove the obsolete trial-only provisioner and account-level trial ledger.
drop function if exists public.provision_first_login_trial(uuid,text);
drop table if exists public.account_trials;

commit;
