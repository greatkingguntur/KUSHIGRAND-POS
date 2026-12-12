begin;
create or replace function public.record_delivery_failure(
 p_restaurant_id uuid,p_delivery_order_id uuid,p_reason text,p_returned boolean default false
) returns boolean language plpgsql security definer set search_path='' as $$
declare v_order public.delivery_orders%rowtype;
begin
 if auth.uid() is null or not public.has_restaurant_role(p_restaurant_id,array['owner','manager','server','cashier']) then
  raise exception 'delivery_failure_access_denied' using errcode='42501';
 end if;
 if nullif(trim(coalesce(p_reason,'')),'') is null then raise exception 'delivery_failure_reason_required' using errcode='22023'; end if;
 select * into v_order from public.delivery_orders where id=p_delivery_order_id and restaurant_id=p_restaurant_id for update;
 if not found then raise exception 'delivery_order_not_found' using errcode='P0002'; end if;
 if v_order.status not in ('assigned','picked_up','ready') then raise exception 'delivery_cannot_be_failed' using errcode='22023'; end if;
 update public.delivery_orders set status='failed',failed_delivery_reason=trim(p_reason),
  returned_at=case when p_returned then now() else returned_at end,updated_at=now()
 where id=p_delivery_order_id and restaurant_id=p_restaurant_id;
 update public.delivery_rider_assignments set status=case when p_returned then 'returned' else 'failed' end,completed_at=now(),reason=trim(p_reason)
 where restaurant_id=p_restaurant_id and delivery_order_id=p_delivery_order_id and status in ('assigned','picked_up');
 insert into public.delivery_tracking_events(restaurant_id,delivery_order_id,event_type,from_status,to_status,actor_user_id,notes,metadata)
 values(p_restaurant_id,p_delivery_order_id,case when p_returned then 'delivery_returned' else 'delivery_failed' end,
  v_order.status,'failed',auth.uid(),trim(p_reason),jsonb_build_object('returned',p_returned));
 return true;
end $$;
revoke all on function public.record_delivery_failure(uuid,uuid,text,boolean) from public,anon;
grant execute on function public.record_delivery_failure(uuid,uuid,text,boolean) to authenticated;
commit;
notify pgrst,'reload schema';