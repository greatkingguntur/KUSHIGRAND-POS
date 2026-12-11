-- Compatibility overload for clients that call hotel food ordering with
-- named arguments p_hotel_id, p_items, p_notes, p_reservation_id.
begin;
create or replace function public.place_hotel_food_order(
 p_hotel_id uuid,p_items jsonb,p_notes text,p_reservation_id uuid
) returns uuid
language sql security definer set search_path=public,pg_temp
as $$
 select public.place_hotel_food_order(p_hotel_id,p_reservation_id,p_items,p_notes);
$$;
revoke all on function public.place_hotel_food_order(uuid,jsonb,text,uuid) from public,anon;
grant execute on function public.place_hotel_food_order(uuid,jsonb,text,uuid) to authenticated;
commit;
notify pgrst,'reload schema';
