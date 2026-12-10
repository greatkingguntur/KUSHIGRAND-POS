-- Enforce role-aware Web POS access. Earlier unified-access migration
-- intentionally treated every active member as every role; this restores
-- the role checks used by security-definer RPCs and entitlement policies.
begin;

create or replace function public.has_restaurant_role(
  p_restaurant_id uuid,
  p_roles text[]
) returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select exists (
    select 1
      from public.restaurant_memberships m
     where m.restaurant_id = p_restaurant_id
       and m.user_id = (select auth.uid())
       and m.status = 'active'
       and (
         lower(m.role) = any (
           select lower(role_name)
             from unnest(coalesce(p_roles, array[]::text[])) as role_values(role_name)
         )
         or (lower(m.role) = 'server' and exists (
           select 1 from unnest(coalesce(p_roles,array[]::text[])) as role_values(role_name)
            where lower(role_name) = 'waiter'
         ))
         or (lower(m.role) = 'waiter' and exists (
           select 1 from unnest(coalesce(p_roles,array[]::text[])) as role_values(role_name)
            where lower(role_name) = 'server'
         ))
       )
  );
$$;

create or replace function public.restaurant_has_app_entitlement(
  p_restaurant_id uuid,
  p_app_role text
) returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select case lower(trim(coalesce(p_app_role,'')))
    when 'master' then public.has_restaurant_role(p_restaurant_id,array['owner','manager'])
    when 'billing' then public.has_restaurant_role(p_restaurant_id,array['owner','manager','cashier'])
    when 'waiter' then public.has_restaurant_role(p_restaurant_id,array['owner','manager','server','waiter'])
    when 'kitchen' then public.has_restaurant_role(p_restaurant_id,array['owner','manager','kitchen'])
    else false
  end;
$$;

revoke all on function public.has_restaurant_role(uuid,text[]) from public,anon;
grant execute on function public.has_restaurant_role(uuid,text[]) to authenticated,service_role;
revoke all on function public.restaurant_has_app_entitlement(uuid,text) from public,anon;
grant execute on function public.restaurant_has_app_entitlement(uuid,text) to authenticated,service_role;

-- Cashiers may see their own tender records for reconciliation. Only owners
-- and managers can read the restaurant-wide payment ledger.
alter table public.payment_transactions enable row level security;
do $$
declare p record;
begin
 for p in select policyname from pg_policies where schemaname='public' and tablename='payment_transactions'
 loop execute format('drop policy if exists %I on public.payment_transactions',p.policyname); end loop;
end $$;
create policy payment_transactions_select_role_scoped
 on public.payment_transactions for select to authenticated
 using (
   public.has_restaurant_role(restaurant_id,array['owner','manager'])
   or (public.has_restaurant_role(restaurant_id,array['cashier']) and received_by=(select auth.uid()))
 );
create policy payment_transactions_insert_role_scoped
 on public.payment_transactions for insert to authenticated
 with check (public.has_restaurant_role(restaurant_id,array['owner','manager','cashier']));
create policy payment_transactions_update_owner_manager
 on public.payment_transactions for update to authenticated
 using (public.has_restaurant_role(restaurant_id,array['owner','manager']))
 with check (public.has_restaurant_role(restaurant_id,array['owner','manager']));
create policy payment_transactions_delete_owner_manager
 on public.payment_transactions for delete to authenticated
 using (public.has_restaurant_role(restaurant_id,array['owner','manager']));

commit;
