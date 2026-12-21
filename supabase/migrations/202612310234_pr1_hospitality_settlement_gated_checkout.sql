-- PR1: authenticated checkout is atomic and requires a reconciled, fully paid folio.
begin;
create or replace function public.hospitality_check_out_stay_settled(
 p_restaurant_id uuid,p_stay_id uuid,p_actual_check_out_at timestamptz default now(),p_notes text default null
) returns public.hospitality_guest_stays
language plpgsql security definer set search_path=''
as $$
declare
 v_user uuid:=auth.uid(); v_stay public.hospitality_guest_stays%rowtype;
 v_folio public.hospitality_guest_folios%rowtype; v_payment_total bigint;
begin
 if v_user is null then raise exception 'Authentication required' using errcode='28000'; end if;
 if not public.has_restaurant_role(p_restaurant_id,array['owner','manager','server']) then
  raise exception 'Hotel checkout access required' using errcode='42501'; end if;
 if p_actual_check_out_at is null or coalesce(char_length(p_notes),0)>2000 then
  raise exception 'Invalid checkout details' using errcode='22023'; end if;
 select * into v_stay from public.hospitality_guest_stays
  where restaurant_id=p_restaurant_id and id=p_stay_id for update;
 if not found then raise exception 'Guest stay not found' using errcode='P0002'; end if;
 if v_stay.status='checked_out' then return v_stay; end if;
 if v_stay.status<>'active' or p_actual_check_out_at<v_stay.actual_check_in_at then
  raise exception 'Guest stay is not eligible for checkout' using errcode='55000'; end if;
 select * into v_folio from public.hospitality_guest_folios
  where restaurant_id=p_restaurant_id and stay_id=p_stay_id for update;
 if not found then raise exception 'Guest folio is missing; checkout is blocked' using errcode='55000'; end if;
 select coalesce(sum(amount_paise),0) into v_payment_total from public.hospitality_folio_payments
  where restaurant_id=p_restaurant_id and folio_id=v_folio.id;
 if v_payment_total<>v_folio.paid_paise then raise exception 'Folio payment ledger does not reconcile' using errcode='55000'; end if;
 if v_folio.status<>'open' or v_folio.total_paise-v_payment_total<>0 then
  raise exception 'Outstanding guest folio balance must be settled before checkout' using errcode='55000'; end if;
 if exists(select 1 from public.hospitality_folio_refunds where restaurant_id=p_restaurant_id
  and folio_id=v_folio.id and status in ('requested','approved')) then
  raise exception 'Pending refund review must be completed before checkout' using errcode='55000'; end if;
 update public.hospitality_guest_stays set status='checked_out',actual_check_out_at=p_actual_check_out_at,
  check_out_by=v_user,notes=case when nullif(trim(coalesce(p_notes,'')),'') is null then notes
   else concat_ws(E'\n',notes,left(trim(p_notes),2000)) end,updated_at=now()
  where restaurant_id=p_restaurant_id and id=p_stay_id returning * into v_stay;
 update public.hospitality_reservations set status='checked_out',updated_by=v_user,updated_at=now()
  where restaurant_id=p_restaurant_id and id=v_stay.reservation_id and status='checked_in';
 update public.hospitality_rooms set status='cleaning',updated_by=v_user,updated_at=now()
  where restaurant_id=p_restaurant_id and id=v_stay.room_id;
 insert into public.hospitality_housekeeping_tasks(restaurant_id,room_id,task_type,status,due_at,notes,created_by,updated_by)
 values(p_restaurant_id,v_stay.room_id,'cleaning','pending',p_actual_check_out_at,
  'Automatic turnover task after settled guest checkout.',v_user,v_user);
 insert into public.hospitality_stay_events(restaurant_id,stay_id,reservation_id,actor_user_id,event_type,details)
 values(p_restaurant_id,v_stay.id,v_stay.reservation_id,v_user,'checked_out',
  jsonb_build_object('room_id',v_stay.room_id,'actual_check_out_at',p_actual_check_out_at,'folio_id',v_folio.id));
 update public.hospitality_guest_folios set status='closed',updated_at=now()
  where restaurant_id=p_restaurant_id and id=v_folio.id;
 return v_stay;
end;
$$;
revoke all on function public.hospitality_check_out_stay_settled(uuid,uuid,timestamptz,text) from public,anon;
grant execute on function public.hospitality_check_out_stay_settled(uuid,uuid,timestamptz,text) to authenticated;
commit;
notify pgrst,'reload schema';
