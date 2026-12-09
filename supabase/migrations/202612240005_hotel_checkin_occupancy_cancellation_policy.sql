-- PR2E: actual check-in occupancy and cancellation policy enforcement.
begin;

alter table public.hotel_reservations
 add column if not exists actual_adults integer,
 add column if not exists actual_children integer,
 add constraint hotel_reservations_actual_adults_check
  check(actual_adults is null or actual_adults between 1 and 20),
 add constraint hotel_reservations_actual_children_check
  check(actual_children is null or actual_children between 0 and 20);

create or replace function public.hotel_check_in_reservation(
 p_reservation_id uuid,
 p_actual_adults integer,
 p_actual_children integer
) returns public.hotel_reservations
language plpgsql security invoker set search_path=''
as $checkin$
declare v_res public.hotel_reservations; v_type public.hotel_room_types; v_result public.hotel_reservations;
begin
 if p_actual_adults is null or p_actual_children is null or p_actual_adults not between 1 and 20 or p_actual_children not between 0 and 20 then
  raise exception 'Actual guest occupancy is invalid' using errcode='22023';
 end if;
 select * into v_res from public.hotel_reservations where id=p_reservation_id for update;
 if not found then raise exception 'Reservation not found' using errcode='P0002'; end if;
 if not public.has_hotel_admin_access(v_res.hotel_id) then
  raise exception 'Hotel administrator access required' using errcode='42501';
 end if;
 select * into v_type from public.hotel_room_types where hotel_id=v_res.hotel_id and id=v_res.room_type_id;
 if p_actual_adults>v_type.max_adults or p_actual_children>v_type.max_children then
  raise exception 'Actual occupancy exceeds the selected room type capacity' using errcode='23514';
 end if;
 update public.hotel_reservations set actual_adults=p_actual_adults,actual_children=p_actual_children,updated_at=now()
  where id=v_res.id;
 select * into v_result from public.hotel_transition_reservation(v_res.id,'checked_in',null);
 return v_result;
end
$checkin$;

create or replace function public.hotel_cancel_reservation(
 p_reservation_id uuid,
 p_reason text
) returns public.hotel_reservations
language plpgsql security invoker set search_path=''
as $cancel$
declare v_res public.hotel_reservations; v_cutoff numeric; v_hours numeric; v_result public.hotel_reservations;
begin
 if nullif(trim(p_reason),'') is null then
  raise exception 'Cancellation reason is required' using errcode='22023';
 end if;
 select * into v_res from public.hotel_reservations where id=p_reservation_id for update;
 if not found then raise exception 'Reservation not found' using errcode='P0002'; end if;
 if not public.has_hotel_admin_access(v_res.hotel_id) then
  raise exception 'Hotel administrator access required' using errcode='42501';
 end if;
 select coalesce(nullif(hp.settings->>'cancellation_cutoff_hours','')::numeric,24)
  into v_cutoff from public.hotel_properties hp where hp.id=v_res.hotel_id;
 v_hours:=extract(epoch from ((v_res.check_in_date::timestamp at time zone 'Asia/Kolkata')-now()))/3600;
 if v_hours<v_cutoff and length(trim(p_reason))<10 then
  raise exception 'Late cancellation requires a detailed reason (at least 10 characters)' using errcode='22023';
 end if;
 select * into v_result from public.hotel_transition_reservation(v_res.id,'cancelled',p_reason);
 return v_result;
end
$cancel$;

revoke all on function public.hotel_check_in_reservation(uuid,integer,integer) from public,anon;
revoke all on function public.hotel_cancel_reservation(uuid,text) from public,anon;
grant execute on function public.hotel_check_in_reservation(uuid,integer,integer),public.hotel_cancel_reservation(uuid,text) to authenticated;

commit;
