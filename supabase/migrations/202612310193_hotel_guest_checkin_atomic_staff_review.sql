-- PR2: perform staff approval, reservation transition, room-state trigger and audit atomically.
begin;
grant select,update on public.hotel_guest_checkin_submissions to authenticated;
drop policy if exists hotel_guest_checkin_staff_read on public.hotel_guest_checkin_submissions;
create policy hotel_guest_checkin_staff_read on public.hotel_guest_checkin_submissions
 for select to authenticated using(public.has_hotel_admin_access(hotel_id));
drop policy if exists hotel_guest_checkin_staff_update on public.hotel_guest_checkin_submissions;
create policy hotel_guest_checkin_staff_update on public.hotel_guest_checkin_submissions
 for update to authenticated using(public.has_hotel_admin_access(hotel_id))
 with check(public.has_hotel_admin_access(hotel_id));

create or replace function public.hotel_review_guest_checkin(
 p_submission_id uuid,p_decision text,p_staff_notes text default null
) returns jsonb language plpgsql security invoker set search_path=''
as $review$
declare
 v_submission public.hotel_guest_checkin_submissions%rowtype;
 v_reservation public.hotel_reservations%rowtype;
 v_user uuid:=(select auth.uid());
begin
 if v_user is null then raise exception 'authentication_required' using errcode='28000'; end if;
 if p_decision not in ('approve','reject') or length(coalesce(p_staff_notes,''))>1000 then
  raise exception 'invalid_review_request' using errcode='22023';
 end if;
 select * into v_submission from public.hotel_guest_checkin_submissions
  where id=p_submission_id for update;
 if not found then raise exception 'checkin_submission_not_found' using errcode='P0002'; end if;
 if not public.has_hotel_admin_access(v_submission.hotel_id) then
  raise exception 'owner_or_manager_required' using errcode='42501';
 end if;
 if v_submission.status<>'pending' then raise exception 'submission_already_reviewed' using errcode='55000'; end if;
 select * into v_reservation from public.hotel_reservations
  where hotel_id=v_submission.hotel_id and id=v_submission.reservation_id for update;
 if not found or v_reservation.status<>'confirmed' then
  raise exception 'reservation_not_eligible_for_checkin' using errcode='55000';
 end if;
 if p_decision='approve' then
  if v_reservation.room_id is null then
   raise exception 'room_assignment_required_before_checkin' using errcode='22023';
  end if;
  v_reservation:=public.hotel_transition_reservation(v_reservation.id,'checked_in',
    'Digital check-in identity verified by hotel staff');
 end if;
 update public.hotel_guest_checkin_submissions set
  status=case when p_decision='approve' then 'approved' else 'rejected' end,
  staff_notes=nullif(trim(coalesce(p_staff_notes,'')),''),
  reviewed_by=v_user,reviewed_at=now(),updated_at=now()
 where id=v_submission.id returning * into v_submission;
 insert into public.hotel_audit_events(hotel_id,actor_user_id,action,entity_type,entity_id,details)
 values(v_submission.hotel_id,v_user,'guest_digital_checkin_'||p_decision,
  'guest_checkin_submission',v_submission.id::text,
  jsonb_build_object('reservation_id',v_submission.reservation_id,
   'reservation_number',v_reservation.reservation_number));
 return jsonb_build_object('submission_id',v_submission.id,'status',v_submission.status,
  'reservation_status',v_reservation.status);
end;
$review$;
revoke all on function public.hotel_review_guest_checkin(uuid,text,text) from public,anon;
grant execute on function public.hotel_review_guest_checkin(uuid,text,text) to authenticated;
commit;
notify pgrst,'reload schema';
