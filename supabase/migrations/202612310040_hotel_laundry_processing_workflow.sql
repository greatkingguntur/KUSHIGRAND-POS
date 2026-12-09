-- PR4D: enforce allowed stage progression and append status history atomically.
begin;
create or replace function public.hotel_transition_laundry_order(
  p_order_id uuid,
  p_target_status text,
  p_notes text default null
) returns public.hotel_laundry_orders
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare v_order public.hotel_laundry_orders; v_allowed boolean := false;
begin
  select * into v_order from public.hotel_laundry_orders
   where id=p_order_id for update;
  if not found then raise exception 'Laundry order not found'; end if;
  if not public.has_hotel_admin_access(v_order.hotel_id) then
    raise exception 'Hotel administrator access required';
  end if;
  v_allowed := case v_order.status
    when 'received' then p_target_status in ('picked_up','cancelled')
    when 'picked_up' then p_target_status in ('washing','cancelled')
    when 'washing' then p_target_status in ('ironing','quality_check','cancelled')
    when 'ironing' then p_target_status in ('quality_check','cancelled')
    when 'quality_check' then p_target_status in ('washing','ready','cancelled')
    when 'ready' then p_target_status in ('delivered','quality_check')
    else false end;
  if not v_allowed then raise exception 'Invalid laundry transition: % to %',v_order.status,p_target_status; end if;
  update public.hotel_laundry_orders set status=p_target_status,
    delivered_at=case when p_target_status='delivered' then now() else delivered_at end,
    updated_at=now(),updated_by=auth.uid()
   where id=p_order_id returning * into v_order;
  insert into public.hotel_laundry_status_events(hotel_id,order_id,from_status,to_status,notes,actor_user_id)
   values(v_order.hotel_id,v_order.id,
     case when p_target_status='received' then null else
       (select from_status from public.hotel_laundry_status_events where order_id=v_order.id order by created_at desc limit 1) end,
     p_target_status,p_notes,auth.uid());
  return v_order;
end $$;
revoke all on function public.hotel_transition_laundry_order(uuid,text,text) from public,anon;
grant execute on function public.hotel_transition_laundry_order(uuid,text,text) to authenticated;
commit;