begin;

create or replace function public.hospitality_change_stay_room(
  p_restaurant_id uuid,
  p_stay_id uuid,
  p_new_room_id uuid,
  p_actor_user_id uuid
) returns public.hospitality_guest_stays
language plpgsql security definer set search_path=public,pg_temp
as $$
declare
  v_stay public.hospitality_guest_stays%rowtype;
  v_reservation public.hospitality_reservations%rowtype;
  v_old_room public.hospitality_rooms%rowtype;
  v_new_room public.hospitality_rooms%rowtype;
begin
  if auth.role()<>'service_role' then
    raise exception 'trusted_service_required' using errcode='42501';
  end if;
  if p_new_room_id is null then raise exception 'room_not_transfer_eligible' using errcode='22023'; end if;
  select * into v_stay from public.hospitality_guest_stays
    where restaurant_id=p_restaurant_id and id=p_stay_id for update;
  if not found then raise exception 'stay_not_found' using errcode='P0002'; end if;
  if v_stay.status<>'active' then raise exception 'stay_not_active' using errcode='P0001'; end if;
  if v_stay.room_id=p_new_room_id then raise exception 'same_room_selected' using errcode='22023'; end if;

  -- Lock both room rows in deterministic order to avoid transfer deadlocks.
  perform 1 from public.hospitality_rooms
    where restaurant_id=p_restaurant_id and id in (v_stay.room_id,p_new_room_id)
    order by id for update;
  select * into v_old_room from public.hospitality_rooms
    where restaurant_id=p_restaurant_id and id=v_stay.room_id and is_active;
  select * into v_new_room from public.hospitality_rooms
    where restaurant_id=p_restaurant_id and id=p_new_room_id and is_active;
  if not found or v_new_room.status not in ('available','reserved') then
    raise exception 'room_not_transfer_eligible' using errcode='P0001';
  end if;
  select * into v_reservation from public.hospitality_reservations
    where restaurant_id=p_restaurant_id and id=v_stay.reservation_id for update;
  if not found then raise exception 'stay_reservation_not_found' using errcode='P0002'; end if;
  if v_reservation.guest_count>v_new_room.capacity then
    raise exception 'room_capacity_exceeded' using errcode='22023';
  end if;
  if exists(select 1 from public.hospitality_guest_stays s where s.restaurant_id=p_restaurant_id
    and s.room_id=p_new_room_id and s.status='active' and s.id<>v_stay.id) then
    raise exception 'room_not_transfer_eligible' using errcode='23505';
  end if;
  if exists(select 1 from public.hospitality_reservations r where r.restaurant_id=p_restaurant_id
    and r.room_id=p_new_room_id and r.id<>v_stay.reservation_id
    and r.status in ('pending','confirmed','checked_in')
    and tstzrange(r.check_in_at,r.check_out_at,'[)') &&
        tstzrange(v_stay.actual_check_in_at,v_stay.expected_check_out_at,'[)')) then
    raise exception 'room_already_reserved' using errcode='23P01';
  end if;

  update public.hospitality_guest_stays set room_id=p_new_room_id,updated_at=now()
    where restaurant_id=p_restaurant_id and id=p_stay_id returning * into v_stay;
  update public.hospitality_reservations set room_id=p_new_room_id,updated_by=p_actor_user_id,updated_at=now()
    where restaurant_id=p_restaurant_id and id=v_reservation.id;
  update public.hospitality_rooms set status='cleaning',updated_by=p_actor_user_id,updated_at=now()
    where restaurant_id=p_restaurant_id and id=v_old_room.id;
  update public.hospitality_rooms set status='occupied',updated_by=p_actor_user_id,updated_at=now()
    where restaurant_id=p_restaurant_id and id=v_new_room.id;
  insert into public.hospitality_housekeeping_tasks(restaurant_id,room_id,task_type,status,due_at,notes,created_by,updated_by)
  values(p_restaurant_id,v_old_room.id,'cleaning','pending',now(),
    'Room turnover after an active guest room transfer.',p_actor_user_id,p_actor_user_id);
  insert into public.hospitality_stay_events(restaurant_id,stay_id,reservation_id,actor_user_id,event_type,details)
  values(p_restaurant_id,v_stay.id,v_stay.reservation_id,p_actor_user_id,'room_changed',
    jsonb_build_object('from_room_id',v_old_room.id,'to_room_id',v_new_room.id));
  return v_stay;
end;
$$;

revoke all on function public.hospitality_change_stay_room(uuid,uuid,uuid,uuid) from public,anon,authenticated;
grant execute on function public.hospitality_change_stay_room(uuid,uuid,uuid,uuid) to service_role;

commit;
