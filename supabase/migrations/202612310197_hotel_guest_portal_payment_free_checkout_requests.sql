-- Guest portal is payment-free: guests may request checkout with a balance due.
-- Hotel staff record in-person payments in Hotel POS; staff approval still requires a zero balance.
begin;

create or replace function public.hotel_guest_portal_request_checkout(
 p_slug text,p_booking_reference text,p_access_code text,p_guest_note text default null
) returns jsonb language plpgsql security definer set search_path=''
as $request$
declare
 v_hotel public.hotel_properties%rowtype;
 v_res public.hotel_reservations%rowtype;
 v_folio public.hotel_guest_folios%rowtype;
 v_total bigint:=0; v_paid bigint:=0;
 v_request public.hotel_guest_checkout_requests%rowtype;
begin
 if coalesce(char_length(p_guest_note),0)>1000 then raise exception 'invalid_checkout_note' using errcode='22023'; end if;
 select * into v_hotel from public.hotel_properties
  where lower(public_booking_slug)=lower(trim(p_slug)) and is_active and public_booking_enabled limit 1;
 if not found then raise exception 'booking_verification_failed' using errcode='42501'; end if;
 select * into v_res from public.hotel_reservations
  where hotel_id=v_hotel.id and upper(reservation_number)=upper(trim(p_booking_reference))
   and guest_portal_access_hash=encode(extensions.digest(upper(trim(p_access_code)),'sha256'),'hex')
  for update;
 if not found then raise exception 'booking_verification_failed' using errcode='42501'; end if;
 if v_res.status<>'checked_in' then raise exception 'active_stay_required' using errcode='55000'; end if;
 select * into v_folio from public.hotel_guest_folios
  where hotel_id=v_hotel.id and reservation_id=v_res.id for update;
 if not found then
  insert into public.hotel_guest_folios(hotel_id,reservation_id,room_id,guest_id)
  values(v_hotel.id,v_res.id,v_res.room_id,v_res.guest_id) returning * into v_folio;
 end if;
 if v_folio.status<>'open' then raise exception 'folio_already_closed' using errcode='55000'; end if;
 select coalesce(sum(amount_paise),0) into v_total from public.hotel_guest_folio_charges where folio_id=v_folio.id;
 select coalesce(sum(amount_paise),0) into v_paid from public.hotel_guest_folio_payments where folio_id=v_folio.id;
 if v_paid>v_total then raise exception 'folio_payment_ledger_invalid' using errcode='55000'; end if;
 -- Guest checkout requests are allowed with an outstanding balance.
 -- Staff approval remains the settlement gate and rechecks the ledger under locks.
 insert into public.hotel_guest_checkout_requests(hotel_id,reservation_id,folio_id,guest_note)
 values(v_hotel.id,v_res.id,v_folio.id,nullif(trim(coalesce(p_guest_note,'')),''))
 on conflict(hotel_id,reservation_id) do update set
  guest_note=excluded.guest_note,
  status=case when hotel_guest_checkout_requests.status='rejected' then 'pending' else hotel_guest_checkout_requests.status end,
  requested_at=case when hotel_guest_checkout_requests.status='rejected' then now() else hotel_guest_checkout_requests.requested_at end
 returning * into v_request;
 return jsonb_build_object('request_id',v_request.id,'status',v_request.status,
  'balance_paise',v_total-v_paid,'requested_at',v_request.requested_at);
end;
$request$;

commit;
notify pgrst,'reload schema';
