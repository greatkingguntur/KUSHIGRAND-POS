-- Secure kitchen item progression and aggregate ticket/order state.
begin;
create or replace function public.update_kitchen_item_status(
  p_restaurant_id uuid,
  p_order_item_id uuid,
  p_status text
) returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_order_id uuid;
  v_ticket_id uuid;
  v_statuses text[];
  v_current_status text;
begin
  if auth.uid() is null then raise exception 'Authentication required' using errcode='28000'; end if;
  if not public.has_restaurant_role(p_restaurant_id,array['owner','manager','kitchen']) then
    raise exception 'Kitchen access required' using errcode='42501';
  end if;
  if p_status not in ('preparing','ready','cancelled') then
    raise exception 'Unsupported kitchen status' using errcode='22023';
  end if;
  select order_id,status into v_order_id,v_current_status
  from public.restaurant_order_items
  where id=p_order_item_id and restaurant_id=p_restaurant_id
  for update;
  if not found then raise exception 'Order item not found' using errcode='P0002'; end if;
  if not ((v_current_status='pending' and p_status in ('preparing','cancelled')) or (v_current_status='preparing' and p_status in ('ready','cancelled'))) then
    raise exception 'Invalid kitchen item status transition' using errcode='55000';
  end if;
  update public.restaurant_order_items
    set status=p_status,updated_at=now()
    where id=p_order_item_id and restaurant_id=p_restaurant_id;
  select id into v_ticket_id from public.kitchen_tickets
    where restaurant_id=p_restaurant_id and order_id=v_order_id
    for update;
  if v_ticket_id is null then raise exception 'Kitchen ticket not found' using errcode='P0002'; end if;
  select array_agg(status) into v_statuses from public.restaurant_order_items
    where restaurant_id=p_restaurant_id and order_id=v_order_id;
  if v_statuses is not null and array_length(v_statuses,1)>0 and array_position(v_statuses,'cancelled') is not null and array_length(v_statuses,1)= (select count(*) from public.restaurant_order_items where restaurant_id=p_restaurant_id and order_id=v_order_id and status='cancelled') then
    update public.kitchen_tickets set status='cancelled',updated_at=now() where id=v_ticket_id;
    update public.restaurant_orders set status='cancelled',updated_at=now() where id=v_order_id and status not in ('voided','completed');
  elsif v_statuses is not null and not ('pending'=any(v_statuses)) and not ('preparing'=any(v_statuses)) then
    update public.kitchen_tickets set status='ready',ready_at=coalesce(ready_at,now()),updated_at=now()
      where id=v_ticket_id;
    update public.restaurant_orders set status='ready',updated_at=now()
      where id=v_order_id and status not in ('cancelled','voided','completed');
  elsif 'preparing'=any(v_statuses) or 'ready'=any(v_statuses) then
    update public.kitchen_tickets set status='preparing',started_at=coalesce(started_at,now()),updated_at=now()
      where id=v_ticket_id;
    update public.restaurant_orders set status='preparing',updated_at=now()
      where id=v_order_id and status not in ('cancelled','voided','completed');
  end if;
end;
$$;
revoke all on function public.update_kitchen_item_status(uuid,uuid,text) from public,anon;
grant execute on function public.update_kitchen_item_status(uuid,uuid,text) to authenticated;
commit;
