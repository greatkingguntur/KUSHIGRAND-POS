-- PR9: allow hotel managers to revoke a guest's self-service portal credential.
begin;

create or replace function public.hotel_revoke_guest_portal_access(
  p_reservation_id uuid
) returns jsonb
language plpgsql
security invoker
set search_path = ''
as $revoke$
declare
  v_res public.hotel_reservations%rowtype;
  v_user uuid := auth.uid();
begin
  if v_user is null then
    raise exception 'authentication_required' using errcode='28000';
  end if;

  select * into v_res
    from public.hotel_reservations
   where id = p_reservation_id
   for update;
  if not found or not public.has_hotel_admin_access(v_res.hotel_id) then
    raise exception 'reservation_not_found_or_access_denied' using errcode='42501';
  end if;

  update public.hotel_reservations
     set guest_portal_access_hash = null,
         updated_at = now()
   where id = v_res.id;

  insert into public.hotel_audit_events(
    hotel_id, actor_user_id, action, entity_type, entity_id, details
  ) values (
    v_res.hotel_id, v_user, 'guest_portal_access_revoked',
    'hotel_reservation', v_res.id::text,
    jsonb_build_object('reservation_number',v_res.reservation_number)
  );

  return jsonb_build_object(
    'reservation_id',v_res.id,
    'booking_reference',v_res.reservation_number,
    'access_revoked',true
  );
end;
$revoke$;

revoke all on function public.hotel_revoke_guest_portal_access(uuid) from public, anon;
grant execute on function public.hotel_revoke_guest_portal_access(uuid) to authenticated;

commit;
notify pgrst,'reload schema';
