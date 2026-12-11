-- Remove the compatibility overload: PostgREST cannot choose between two
-- functions when the client supplies the same named arguments.
-- Keep the canonical signature (p_hotel_id, p_reservation_id, p_items, p_notes).
begin;
drop function if exists public.place_hotel_food_order(uuid,jsonb,text,uuid);
commit;
notify pgrst,'reload schema';
