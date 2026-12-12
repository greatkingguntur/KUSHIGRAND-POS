-- PR3: guest folio visibility, balance-safe checkout requests and post-stay feedback.
-- Reuses hotel_guest_folios / charges / payments created by the Hotel POS.
begin;

create table if not exists public.hotel_guest_checkout_requests (
 id uuid primary key default gen_random_uuid(),
 hotel_id uuid not null references public.hotel_properties(id) on delete restrict,
 reservation_id uuid not null references public.hotel_reservations(id) on delete restrict,
 folio_id uuid not null references public.hotel_guest_folios(id) on delete restrict,
 status text not null default 'pending' check(status in ('pending','approved','rejected')),
 guest_note text check(guest_note is null or char_length(guest_note)<=1000),
 staff_note text check(staff_note is null or char_length(staff_note)<=1000),
 requested_at timestamptz not null default now(),
 reviewed_at timestamptz,
 reviewed_by uuid references auth.users(id) on delete set null,
 unique(hotel_id,reservation_id)
);
create index if not exists hotel_guest_checkout_requests_queue_idx
 on public.hotel_guest_checkout_requests(hotel_id,status,requested_at desc);
alter table public.hotel_guest_checkout_requests enable row level security;
revoke all on public.hotel_guest_checkout_requests from anon,authenticated;
grant all on public.hotel_guest_checkout_requests to service_role;
create policy hotel_guest_checkout_staff_read on public.hotel_guest_checkout_requests
 for select to authenticated using(public.has_hotel_admin_access(hotel_id));
grant select on public.hotel_guest_checkout_requests to authenticated;

create table if not exists public.hotel_guest_feedback (
 id uuid primary key default gen_random_uuid(),
 hotel_id uuid not null references public.hotel_properties(id) on delete restrict,
 reservation_id uuid not null references public.hotel_reservations(id) on delete restrict,
 guest_id uuid not null references public.hotel_guests(id) on delete restrict,
 overall_rating smallint not null check(overall_rating between 1 and 5),
 cleanliness_rating smallint not null check(cleanliness_rating between 1 and 5),
 food_service_rating smallint not null check(food_service_rating between 1 and 5),
 staff_rating smallint not null check(staff_rating between 1 and 5),
 comments text check(comments is null or char_length(comments)<=3000),
 moderation_status text not null default 'pending' check(moderation_status in ('pending','published','hidden')),
 management_response text check(management_response is null or char_length(management_response)<=2000),
 responded_by uuid references auth.users(id) on delete set null,
 responded_at timestamptz,
 created_at timestamptz not null default now(),
 updated_at timestamptz not null default now(),
 unique(hotel_id,reservation_id)
);
create index if not exists hotel_guest_feedback_dashboard_idx
 on public.hotel_guest_feedback(hotel_id,created_at desc);
alter table public.hotel_guest_feedback enable row level security;
revoke all on public.hotel_guest_feedback from anon,authenticated;
grant all on public.hotel_guest_feedback to service_role;
create policy hotel_guest_feedback_management_read on public.hotel_guest_feedback
 for select to authenticated using(public.has_hotel_admin_access(hotel_id));
create policy hotel_guest_feedback_management_update on public.hotel_guest_feedback
 for update to authenticated using(public.has_hotel_admin_access(hotel_id))
 with check(public.has_hotel_admin_access(hotel_id));
grant select,update on public.hotel_guest_feedback to authenticated;

-- The access code is hashed exactly as it is for PR1/PR2. Guests can read only
-- the reservation identified by that code; operational tables remain private.
create or replace function public.hotel_guest_portal_folio(
 p_slug text,p_booking_reference text,p_access_code text
) returns jsonb language plpgsql security definer set search_path=''
as $folio$
declare
 v_hotel public.hotel_properties%rowtype;
 v_res public.hotel_reservations%rowtype;
 v_room public.hotel_rooms%rowtype;
 v_guest public.hotel_guests%rowtype;
 v_folio public.hotel_guest_folios%rowtype;
 v_charges jsonb:='[]'::jsonb;
 v_payments jsonb:='[]'::jsonb;
 v_total bigint:=0;
 v_paid bigint:=0;
 v_feedback jsonb:=null;
 v_checkout jsonb:=null;
begin
 if p_slug is null or p_booking_reference is null or p_access_code is null
  or length(trim(p_access_code))<8 then
  raise exception 'booking_verification_failed' using errcode='22023';
 end if;
 select * into v_hotel from public.hotel_properties
  where lower(public_booking_slug)=lower(trim(p_slug)) and is_active and public_booking_enabled limit 1;
 if not found then raise exception 'booking_verification_failed' using errcode='42501'; end if;
 select * into v_res from public.hotel_reservations
  where hotel_id=v_hotel.id and upper(reservation_number)=upper(trim(p_booking_reference))
   and guest_portal_access_hash=encode(extensions.digest(upper(trim(p_access_code)),'sha256'),'hex');
 if not found then raise exception 'booking_verification_failed' using errcode='42501'; end if;
 select * into v_room from public.hotel_rooms where hotel_id=v_hotel.id and id=v_res.room_id;
 select * into v_guest from public.hotel_guests where hotel_id=v_hotel.id and id=v_res.guest_id;
 select * into v_folio from public.hotel_guest_folios
  where hotel_id=v_hotel.id and reservation_id=v_res.id;
 if found then
  select coalesce(jsonb_agg(jsonb_build_object(
   'id',c.id,'source_type',c.source_type,'description',c.description,
   'quantity',c.quantity,'unit_amount_paise',c.unit_amount_paise,
   'amount_paise',c.amount_paise,'created_at',c.created_at
  ) order by c.created_at,c.id),'[]'::jsonb),coalesce(sum(c.amount_paise),0)
   into v_charges,v_total from public.hotel_guest_folio_charges c where c.folio_id=v_folio.id;
  select coalesce(jsonb_agg(jsonb_build_object(
   'id',p.id,'amount_paise',p.amount_paise,'payment_method',p.payment_method,
   'reference',p.reference,'received_at',p.received_at
  ) order by p.received_at,p.id),'[]'::jsonb),coalesce(sum(p.amount_paise),0)
   into v_payments,v_paid from public.hotel_guest_folio_payments p where p.folio_id=v_folio.id;
 end if;
 select case when f.id is null then null else jsonb_build_object(
  'id',f.id,'overall_rating',f.overall_rating,'cleanliness_rating',f.cleanliness_rating,
  'food_service_rating',f.food_service_rating,'staff_rating',f.staff_rating,
  'comments',f.comments,'moderation_status',f.moderation_status,
  'management_response',f.management_response,'created_at',f.created_at
 ) end into v_feedback from public.hotel_guest_feedback f
 where f.hotel_id=v_hotel.id and f.reservation_id=v_res.id;
 select case when q.id is null then null else jsonb_build_object(
  'id',q.id,'status',q.status,'guest_note',q.guest_note,'staff_note',q.staff_note,
  'requested_at',q.requested_at,'reviewed_at',q.reviewed_at
 ) end into v_checkout from public.hotel_guest_checkout_requests q
 where q.hotel_id=v_hotel.id and q.reservation_id=v_res.id;
 return jsonb_build_object(
  'hotel',jsonb_build_object('name',v_hotel.display_name,'currency',v_hotel.currency_code,
    'check_in_time',v_hotel.check_in_time,'check_out_time',v_hotel.check_out_time),
  'reservation',jsonb_build_object('id',v_res.id,'reference',v_res.reservation_number,
    'status',v_res.status,'check_in_date',v_res.check_in_date,'check_out_date',v_res.check_out_date,
    'adults',v_res.adults,'children',v_res.children,
    'room_number',v_room.room_number,'room_name',v_room.room_name,
    'guest_name',v_guest.full_name),
  'folio',jsonb_build_object('id',v_folio.id,'status',v_folio.status,
    'charges',v_charges,'payments',v_payments,'total_paise',v_total,
    'paid_paise',v_paid,'balance_paise',greatest(v_total-v_paid,0)),
  'checkout',v_checkout,'feedback',v_feedback
 );
end;
$folio$;
revoke all on function public.hotel_guest_portal_folio(text,text,text) from public,authenticated;
grant execute on function public.hotel_guest_portal_folio(text,text,text) to anon;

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
 if v_total-v_paid>0 then
  raise exception 'outstanding_balance_due: % paise',v_total-v_paid using errcode='23514';
 end if;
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
revoke all on function public.hotel_guest_portal_request_checkout(text,text,text,text) from public,authenticated;
grant execute on function public.hotel_guest_portal_request_checkout(text,text,text,text) to anon;

-- Staff approval rechecks the ledger under locks, closes the existing hotel folio,
-- and transitions the reservation so the established room-state trigger marks it dirty/cleaning.
create or replace function public.hotel_review_guest_checkout(
 p_request_id uuid,p_decision text,p_staff_note text default null
) returns jsonb language plpgsql security invoker set search_path=''
as $review$
declare
 v_request public.hotel_guest_checkout_requests%rowtype;
 v_res public.hotel_reservations%rowtype;
 v_folio public.hotel_guest_folios%rowtype;
 v_total bigint:=0; v_paid bigint:=0; v_user uuid:=auth.uid();
begin
 if v_user is null then raise exception 'authentication_required' using errcode='28000'; end if;
 if p_decision not in ('approve','reject') or coalesce(char_length(p_staff_note),0)>1000 then
  raise exception 'invalid_review_request' using errcode='22023';
 end if;
 select * into v_request from public.hotel_guest_checkout_requests where id=p_request_id for update;
 if not found or not public.has_hotel_admin_access(v_request.hotel_id) then
  raise exception 'checkout_review_access_denied' using errcode='42501';
 end if;
 if v_request.status<>'pending' then raise exception 'checkout_request_already_reviewed' using errcode='55000'; end if;
 select * into v_res from public.hotel_reservations
  where hotel_id=v_request.hotel_id and id=v_request.reservation_id for update;
 select * into v_folio from public.hotel_guest_folios
  where hotel_id=v_request.hotel_id and id=v_request.folio_id for update;
 if v_res.status<>'checked_in' or v_folio.status<>'open' then
  raise exception 'stay_or_folio_not_eligible' using errcode='55000';
 end if;
 if p_decision='approve' then
  select coalesce(sum(amount_paise),0) into v_total from public.hotel_guest_folio_charges where folio_id=v_folio.id;
  select coalesce(sum(amount_paise),0) into v_paid from public.hotel_guest_folio_payments where folio_id=v_folio.id;
  if v_paid<>v_total then
   raise exception 'outstanding_balance_due: % paise',v_total-v_paid using errcode='23514';
  end if;
  update public.hotel_guest_folios set status='closed',updated_at=now() where id=v_folio.id;
  update public.hotel_reservations set status='checked_out',updated_at=now()
   where hotel_id=v_res.hotel_id and id=v_res.id;
 end if;
 update public.hotel_guest_checkout_requests set
  status=case when p_decision='approve' then 'approved' else 'rejected' end,
  staff_note=nullif(trim(coalesce(p_staff_note,'')),''),
  reviewed_by=v_user,reviewed_at=now()
 where id=v_request.id returning * into v_request;
 insert into public.hotel_audit_events(hotel_id,actor_user_id,action,entity_type,entity_id,details)
 values(v_request.hotel_id,v_user,'guest_digital_checkout_'||p_decision,
  'guest_checkout_request',v_request.id::text,
  jsonb_build_object('reservation_id',v_request.reservation_id,'folio_id',v_request.folio_id,
   'total_paise',v_total,'paid_paise',v_paid));
 return jsonb_build_object('request_id',v_request.id,'status',v_request.status,
  'reservation_status',case when p_decision='approve' then 'checked_out' else v_res.status end);
end;
$review$;
revoke all on function public.hotel_review_guest_checkout(uuid,text,text) from public,anon;
grant execute on function public.hotel_review_guest_checkout(uuid,text,text) to authenticated;

create or replace function public.hotel_guest_portal_submit_feedback(
 p_slug text,p_booking_reference text,p_access_code text,
 p_overall smallint,p_cleanliness smallint,p_food_service smallint,
 p_staff smallint,p_comments text default null
) returns uuid language plpgsql security definer set search_path=''
as $feedback$
declare
 v_hotel public.hotel_properties%rowtype; v_res public.hotel_reservations%rowtype; v_id uuid;
begin
 if p_overall not between 1 and 5 or p_cleanliness not between 1 and 5
  or p_food_service not between 1 and 5 or p_staff not between 1 and 5
  or coalesce(char_length(p_comments),0)>3000 then
  raise exception 'invalid_feedback' using errcode='22023';
 end if;
 select * into v_hotel from public.hotel_properties
  where lower(public_booking_slug)=lower(trim(p_slug)) and is_active and public_booking_enabled limit 1;
 if not found then raise exception 'booking_verification_failed' using errcode='42501'; end if;
 select * into v_res from public.hotel_reservations
  where hotel_id=v_hotel.id and upper(reservation_number)=upper(trim(p_booking_reference))
   and guest_portal_access_hash=encode(extensions.digest(upper(trim(p_access_code)),'sha256'),'hex');
 if not found or v_res.status<>'checked_out' then
  raise exception 'completed_stay_required' using errcode='42501';
 end if;
 insert into public.hotel_guest_feedback(hotel_id,reservation_id,guest_id,overall_rating,
  cleanliness_rating,food_service_rating,staff_rating,comments)
 values(v_hotel.id,v_res.id,v_res.guest_id,p_overall,p_cleanliness,p_food_service,p_staff,
  nullif(trim(coalesce(p_comments,'')),''))
 on conflict(hotel_id,reservation_id) do update set
  overall_rating=excluded.overall_rating,cleanliness_rating=excluded.cleanliness_rating,
  food_service_rating=excluded.food_service_rating,staff_rating=excluded.staff_rating,
  comments=excluded.comments,moderation_status='pending',updated_at=now()
 returning id into v_id;
 insert into public.hotel_audit_events(hotel_id,actor_user_id,action,entity_type,entity_id,details)
 values(v_hotel.id,null,'guest_feedback_submitted','guest_feedback',v_id::text,
  jsonb_build_object('reservation_id',v_res.id));
 return v_id;
end;
$feedback$;
revoke all on function public.hotel_guest_portal_submit_feedback(text,text,text,smallint,smallint,smallint,smallint,text) from public,authenticated;
grant execute on function public.hotel_guest_portal_submit_feedback(text,text,text,smallint,smallint,smallint,smallint,text) to anon;

create or replace function public.hotel_review_guest_feedback(
 p_feedback_id uuid,p_moderation_status text,p_response text default null
) returns void language plpgsql security invoker set search_path=''
as $moderate$
declare v_feedback public.hotel_guest_feedback%rowtype;
begin
 if auth.uid() is null or p_moderation_status not in ('published','hidden')
  or coalesce(char_length(p_response),0)>2000 then
  raise exception 'invalid_feedback_review' using errcode='22023';
 end if;
 select * into v_feedback from public.hotel_guest_feedback where id=p_feedback_id for update;
 if not found or not public.has_hotel_admin_access(v_feedback.hotel_id) then
  raise exception 'feedback_review_access_denied' using errcode='42501';
 end if;
 update public.hotel_guest_feedback set moderation_status=p_moderation_status,
  management_response=nullif(trim(coalesce(p_response,'')),''),
  responded_by=case when nullif(trim(coalesce(p_response,'')),'') is null then null else auth.uid() end,
  responded_at=case when nullif(trim(coalesce(p_response,'')),'') is null then null else now() end,
  updated_at=now() where id=p_feedback_id;
 insert into public.hotel_audit_events(hotel_id,actor_user_id,action,entity_type,entity_id,details)
 values(v_feedback.hotel_id,auth.uid(),'guest_feedback_moderated','guest_feedback',p_feedback_id::text,
  jsonb_build_object('moderation_status',p_moderation_status));
end;
$moderate$;
revoke all on function public.hotel_review_guest_feedback(uuid,text,text) from public,anon;
grant execute on function public.hotel_review_guest_feedback(uuid,text,text) to authenticated;

commit;
notify pgrst,'reload schema';
