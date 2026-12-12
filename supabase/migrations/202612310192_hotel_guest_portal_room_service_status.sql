-- PR2 follow-up: let a verified guest securely track room-service and KOT progress.
begin;
create or replace function public.hotel_guest_portal_room_service_status(
 p_slug text,p_booking_reference text,p_access_code text
) returns jsonb language plpgsql security definer set search_path=''
as $status$
declare v_hotel_id uuid; v_res public.hotel_reservations%rowtype; v_result jsonb;
begin
 select id into v_hotel_id from public.hotel_properties
  where lower(public_booking_slug)=lower(trim(p_slug)) and is_active and public_booking_enabled limit 1;
 if v_hotel_id is null then raise exception 'booking_not_found' using errcode='P0002'; end if;
 select * into v_res from public.hotel_reservations
  where hotel_id=v_hotel_id and upper(reservation_number)=upper(trim(p_booking_reference))
   and guest_portal_access_hash=encode(extensions.digest(upper(trim(p_access_code)),'sha256'),'hex')
  limit 1;
 if not found then raise exception 'booking_not_found' using errcode='P0002'; end if;
 select coalesce(jsonb_agg(jsonb_build_object(
  'order_id',o.id,'order_number',o.order_number,'status',o.status,'created_at',o.created_at,
  'total_paise',o.total_paise,'room_number',r.room_number,
  'kitchen_status',kt.status,'kitchen_station',kt.station,
  'items',coalesce((select jsonb_agg(jsonb_build_object('name',oi.item_name,'quantity',oi.quantity,'status',oi.status,'instructions',oi.special_instructions) order by oi.created_at)
    from public.restaurant_order_items oi where oi.order_id=o.id),'[]'::jsonb)
 ) order by o.created_at desc),'[]'::jsonb) into v_result
 from public.hotel_guest_portal_room_service_requests q
 join public.restaurant_orders o on o.id=q.order_id
 left join public.hotel_reservations hr on hr.id=q.reservation_id and hr.hotel_id=q.hotel_id
 left join public.hotel_rooms r on r.id=hr.room_id and r.hotel_id=hr.hotel_id
 left join lateral (select status,station from public.kitchen_tickets where order_id=o.id order by created_at desc limit 1) kt on true
 where q.hotel_id=v_hotel_id and q.reservation_id=v_res.id;
 return v_result;
end;
$status$;
revoke all on function public.hotel_guest_portal_room_service_status(text,text,text) from public,authenticated;
grant execute on function public.hotel_guest_portal_room_service_status(text,text,text) to anon;
commit;
notify pgrst,'reload schema';
