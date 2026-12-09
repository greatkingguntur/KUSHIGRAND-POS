begin;

create or replace function public.hospitality_extend_stay(
  p_restaurant_id uuid,
  p_stay_id uuid,
  p_new_expected_check_out_at timestamptz,
  p_actor_user_id uuid
) returns public.hospitality_guest_stays
language plpgsql security definer set search_path=public,pg_temp
as $$
declare
  v_stay public.hospitality_guest_stays%rowtype;
  v_reservation public.hospitality_reservations%rowtype;
begin
  if auth.role()<>'service_role' then
    raise exception 'trusted_service_required' using errcode='42501';
  end if;
  if p_new_expected_check_out_at is null then
    raise exception 'checkout_must_be_later' using errcode='22023';
  end if;
  select * into v_stay from public.hospitality_guest_stays
    where restaurant_id=p_restaurant_id and id=p_stay_id for update;
  if not found then raise exception 'stay_not_found' using errcode='P0002'; end if;
  if v_stay.status<>'active' then raise exception 'stay_not_active' using errcode='P0001'; end if;
  if p_new_expected_check_out_at<=v_stay.expected_check_out_at then
    raise exception 'checkout_must_be_later' using errcode='22023';
  end if;
  select * into v_reservation from public.hospitality_reservations
    where restaurant_id=p_restaurant_id and id=v_stay.reservation_id for update;
  if not found or v_reservation.status<>'checked_in' then
    raise exception 'stay_not_active' using errcode='P0001';
  end if;
  if exists(select 1 from public.hospitality_reservations r
    where r.restaurant_id=p_restaurant_id and r.room_id=v_stay.room_id
      and r.id<>v_stay.reservation_id and r.status in ('pending','confirmed','checked_in')
      and tstzrange(r.check_in_at,r.check_out_at,'[)') &&
          tstzrange(v_stay.actual_check_in_at,p_new_expected_check_out_at,'[)')) then
    raise exception 'room_already_reserved' using errcode='23P01';
  end if;
  update public.hospitality_guest_stays set expected_check_out_at=p_new_expected_check_out_at,updated_at=now()
    where restaurant_id=p_restaurant_id and id=p_stay_id returning * into v_stay;
  update public.hospitality_reservations set check_out_at=p_new_expected_check_out_at,updated_by=p_actor_user_id,updated_at=now()
    where restaurant_id=p_restaurant_id and id=v_reservation.id;
  insert into public.hospitality_stay_events(restaurant_id,stay_id,reservation_id,actor_user_id,event_type,details)
  values(p_restaurant_id,v_stay.id,v_stay.reservation_id,p_actor_user_id,'stay_extended',
    jsonb_build_object('previous_expected_check_out_at',v_reservation.check_out_at,'new_expected_check_out_at',p_new_expected_check_out_at));
  return v_stay;
end;
$$;

revoke all on function public.hospitality_extend_stay(uuid,uuid,timestamptz,uuid) from public,anon,authenticated;
grant execute on function public.hospitality_extend_stay(uuid,uuid,timestamptz,uuid) to service_role;

commit;
