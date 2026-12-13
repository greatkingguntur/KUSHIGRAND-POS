begin;

create or replace function public.hotel_guest_portal_staff_credentials(
  p_reservation_id uuid
) returns jsonb
language plpgsql
security definer
set search_path = ''
as $staff_credentials$
declare
  v_user uuid := auth.uid();
  v_res public.hotel_reservations%rowtype;
  v_hotel public.hotel_properties%rowtype;
  v_code text;
begin
  if v_user is null then
    raise exception 'authentication_required' using errcode='42501';
  end if;

  select r.* into v_res
    from public.hotel_reservations r
    join public.hotel_properties h on h.id = r.hotel_id
    join public.restaurant_memberships m on m.restaurant_id = h.restaurant_id
   where r.id = p_reservation_id
     and m.user_id = v_user
     and m.status = 'active'
     and m.role in ('owner','manager')
   limit 1
   for update of r;
  if not found then
    raise exception 'reservation_not_found_or_access_denied' using errcode='42501';
  end if;

  if v_res.status not in ('pending','confirmed','checked_in','checked_out') then
    raise exception 'reservation_not_eligible_for_guest_portal' using errcode='22023';
  end if;

  select * into v_hotel from public.hotel_properties where id = v_res.hotel_id;
  v_code := upper(encode(extensions.gen_random_bytes(8),'hex'));

  update public.hotel_reservations
     set guest_portal_access_hash = encode(extensions.digest(v_code,'sha256'),'hex'),
         updated_at = now()
   where id = v_res.id;

  return jsonb_build_object(
    'reservation_id',v_res.id,
    'booking_reference',v_res.reservation_number,
    'access_code',v_code,
    'property_slug',v_hotel.public_booking_slug
  );
end;
$staff_credentials$;

revoke all on function public.hotel_guest_portal_staff_credentials(uuid) from public, anon;
grant execute on function public.hotel_guest_portal_staff_credentials(uuid) to authenticated;

commit;
