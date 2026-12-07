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

commit;
