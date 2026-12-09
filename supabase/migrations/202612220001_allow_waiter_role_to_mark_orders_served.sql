-- Allow the waiter role to complete the ready -> served handoff.
-- Keep the transition guarded by order and item readiness.
begin;
create or replace function public.mark_waiter_order_served(
  p_restaurant_id uuid,
  p_order_id uuid
) returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_table_id uuid;
begin
  if auth.uid() is null then
    raise exception 'Authentication required' using errcode='28000';
  end if;

  if not public.has_restaurant_role(
    p_restaurant_id,
    array['owner','manager','server','waiter']
  ) then
    raise exception 'Waiter or manager access required' using errcode='42501';
  end if;

  select table_id into v_table_id
  from public.restaurant_orders
  where id=p_order_id
    and restaurant_id=p_restaurant_id
    and status='ready'
  for update;

  if not found then
    raise exception 'Order is not ready to be served' using errcode='55000';
  end if;

  if exists (
    select 1
    from public.restaurant_order_items
    where restaurant_id=p_restaurant_id
      and order_id=p_order_id
      and status not in ('ready','cancelled')
  ) then
    raise exception 'All active order items must be ready before serving' using errcode='55000';
  end if;

  update public.restaurant_order_items
  set status='served',updated_at=now()
  where restaurant_id=p_restaurant_id
    and order_id=p_order_id
    and status='ready';

  update public.kitchen_tickets
  set status='served',updated_at=now()
  where restaurant_id=p_restaurant_id
    and order_id=p_order_id;

  update public.restaurant_orders
  set status='served',updated_at=now()
  where restaurant_id=p_restaurant_id
    and id=p_order_id
    and status='ready';

  if v_table_id is not null
     and not exists (
       select 1
       from public.restaurant_orders
       where restaurant_id=p_restaurant_id
         and table_id=v_table_id
         and id<>p_order_id
         and status in ('submitted','accepted','preparing','ready')
     ) then
    update public.dining_tables
    set status='available',updated_at=now()
    where restaurant_id=p_restaurant_id
      and id=v_table_id
      and status='occupied';
  end if;
end;
$$;

revoke all on function public.mark_waiter_order_served(uuid,uuid) from public,anon;
grant execute on function public.mark_waiter_order_served(uuid,uuid) to authenticated;
commit;
