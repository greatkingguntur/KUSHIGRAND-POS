begin;

-- PR11: one tenant-scoped lifecycle timeline and notification outbox that
-- connects existing hotel reservations, stays, folios and operational teams.
create table if not exists public.hotel_guest_lifecycle_events (
  id uuid primary key default gen_random_uuid(),
  hotel_id uuid not null references public.hotel_properties(id) on delete cascade,
  reservation_id uuid references public.hotel_reservations(id) on delete restrict,
  guest_id uuid references public.hotel_guests(id) on delete restrict,
  room_id uuid references public.hotel_rooms(id) on delete restrict,
  event_type text not null check (event_type in (
    'reservation_created','reservation_confirmed','reservation_cancelled',
    'checked_in','room_changed','room_service_posted','charge_posted',
    'payment_received','checkout_requested','checked_out',
    'housekeeping_assigned','room_cleaned','room_inspected',
    'maintenance_reported','maintenance_completed',
    'laundry_received','laundry_completed','lost_found_registered',
    'guest_message_queued'
  )),
  source_type text,
  source_id uuid,
  idempotency_key uuid not null,
  details jsonb not null default '{}'::jsonb check (jsonb_typeof(details)='object'),
  actor_user_id uuid references auth.users(id) on delete set null,
  occurred_at timestamptz not null default now(),
  created_at timestamptz not null default now(),
  unique(hotel_id,idempotency_key)
);
create index if not exists hotel_guest_lifecycle_events_timeline_idx
 on public.hotel_guest_lifecycle_events(hotel_id,occurred_at desc);
create index if not exists hotel_guest_lifecycle_events_reservation_idx
 on public.hotel_guest_lifecycle_events(hotel_id,reservation_id,occurred_at desc);

create table if not exists public.hotel_guest_notification_outbox (
  id uuid primary key default gen_random_uuid(),
  hotel_id uuid not null references public.hotel_properties(id) on delete cascade,
  reservation_id uuid references public.hotel_reservations(id) on delete restrict,
  guest_id uuid references public.hotel_guests(id) on delete restrict,
  channel text not null check(channel in ('email','sms','whatsapp','in_app')),
  template_key text not null check(char_length(trim(template_key)) between 2 and 80),
  recipient text not null check(char_length(trim(recipient)) between 2 and 320),
  payload jsonb not null default '{}'::jsonb check(jsonb_typeof(payload)='object'),
  status text not null default 'queued' check(status in ('queued','processing','sent','failed','cancelled')),
  attempts integer not null default 0 check(attempts between 0 and 20),
  next_attempt_at timestamptz not null default now(),
  provider_message_id text,
  last_error text,
  idempotency_key uuid not null,
  created_by uuid references auth.users(id) on delete set null,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique(hotel_id,idempotency_key)
);
create index if not exists hotel_guest_notification_outbox_queue_idx
 on public.hotel_guest_notification_outbox(status,next_attempt_at,created_at)
 where status in ('queued','failed');

alter table public.hotel_guest_lifecycle_events enable row level security;
alter table public.hotel_guest_notification_outbox enable row level security;
revoke all on public.hotel_guest_lifecycle_events,public.hotel_guest_notification_outbox from public,anon,authenticated;
grant select on public.hotel_guest_lifecycle_events,public.hotel_guest_notification_outbox to authenticated;
grant all on public.hotel_guest_lifecycle_events,public.hotel_guest_notification_outbox to service_role;

create policy hotel_guest_lifecycle_events_member_read on public.hotel_guest_lifecycle_events
 for select to authenticated using(public.is_hotel_member(hotel_id));
create policy hotel_guest_notification_outbox_admin_read on public.hotel_guest_notification_outbox
 for select to authenticated using(public.has_hotel_admin_access(hotel_id));

create or replace function public.hotel_record_guest_lifecycle_event(
 p_hotel_id uuid,
 p_event_type text,
 p_idempotency_key uuid,
 p_reservation_id uuid default null,
 p_guest_id uuid default null,
 p_room_id uuid default null,
 p_source_type text default null,
 p_source_id uuid default null,
 p_details jsonb default '{}'::jsonb
) returns public.hotel_guest_lifecycle_events
language plpgsql security definer set search_path=''
as $lifecycle_event$
declare v_event public.hotel_guest_lifecycle_events%rowtype;
begin
 if auth.uid() is null then raise exception 'authentication_required' using errcode='42501'; end if;
 if not public.is_hotel_member(p_hotel_id) then raise exception 'hotel_membership_required' using errcode='42501'; end if;
 if p_event_type not in (
  'reservation_created','reservation_confirmed','reservation_cancelled',
  'checked_in','room_changed','room_service_posted','charge_posted',
  'payment_received','checkout_requested','checked_out',
  'housekeeping_assigned','room_cleaned','room_inspected',
  'maintenance_reported','maintenance_completed',
  'laundry_received','laundry_completed','lost_found_registered',
  'guest_message_queued'
 ) then raise exception 'invalid_lifecycle_event' using errcode='22023'; end if;
 if p_idempotency_key is null or jsonb_typeof(coalesce(p_details,'{}'::jsonb))<>'object' then
  raise exception 'invalid_lifecycle_event_payload' using errcode='22023';
 end if;
 if p_reservation_id is not null and not exists(
  select 1 from public.hotel_reservations r where r.id=p_reservation_id and r.hotel_id=p_hotel_id
 ) then raise exception 'reservation_not_found' using errcode='23503'; end if;
 if p_guest_id is not null and not exists(
  select 1 from public.hotel_guests g where g.id=p_guest_id and g.hotel_id=p_hotel_id
 ) then raise exception 'guest_not_found' using errcode='23503'; end if;
 if p_room_id is not null and not exists(
  select 1 from public.hotel_rooms r where r.id=p_room_id and r.hotel_id=p_hotel_id
 ) then raise exception 'room_not_found' using errcode='23503'; end if;
 insert into public.hotel_guest_lifecycle_events(
  hotel_id,reservation_id,guest_id,room_id,event_type,source_type,source_id,
  idempotency_key,details,actor_user_id
 ) values(
  p_hotel_id,p_reservation_id,p_guest_id,p_room_id,p_event_type,
  nullif(trim(p_source_type),''),p_source_id,p_idempotency_key,
  coalesce(p_details,'{}'::jsonb),auth.uid()
 ) on conflict(hotel_id,idempotency_key) do update
  set idempotency_key=excluded.idempotency_key
 returning * into v_event;
 return v_event;
end;
$lifecycle_event$;

create or replace function public.hotel_queue_guest_notification(
 p_hotel_id uuid,
 p_channel text,
 p_template_key text,
 p_recipient text,
 p_idempotency_key uuid,
 p_reservation_id uuid default null,
 p_guest_id uuid default null,
 p_payload jsonb default '{}'::jsonb
) returns public.hotel_guest_notification_outbox
language plpgsql security definer set search_path=''
as $notification$
declare v_item public.hotel_guest_notification_outbox%rowtype;
begin
 if auth.uid() is null then raise exception 'authentication_required' using errcode='42501'; end if;
 if not public.has_hotel_admin_access(p_hotel_id) then raise exception 'hotel_admin_required' using errcode='42501'; end if;
 if p_channel not in ('email','sms','whatsapp','in_app')
  or nullif(trim(p_template_key),'') is null
  or nullif(trim(p_recipient),'') is null
  or p_idempotency_key is null
  or jsonb_typeof(coalesce(p_payload,'{}'::jsonb))<>'object' then
  raise exception 'invalid_guest_notification' using errcode='22023';
 end if;
 if p_reservation_id is not null and not exists(
  select 1 from public.hotel_reservations r where r.id=p_reservation_id and r.hotel_id=p_hotel_id
 ) then raise exception 'reservation_not_found' using errcode='23503'; end if;
 if p_guest_id is not null and not exists(
  select 1 from public.hotel_guests g where g.id=p_guest_id and g.hotel_id=p_hotel_id
 ) then raise exception 'guest_not_found' using errcode='23503'; end if;
 insert into public.hotel_guest_notification_outbox(
  hotel_id,reservation_id,guest_id,channel,template_key,recipient,payload,
  idempotency_key,created_by
 ) values(
  p_hotel_id,p_reservation_id,p_guest_id,p_channel,trim(p_template_key),
  trim(p_recipient),coalesce(p_payload,'{}'::jsonb),p_idempotency_key,auth.uid()
 ) on conflict(hotel_id,idempotency_key) do update
  set idempotency_key=excluded.idempotency_key
 returning * into v_item;
 return v_item;
end;
$notification$;

create or replace function public.hotel_guest_lifecycle_dashboard(
 p_hotel_id uuid,
 p_from timestamptz default date_trunc('day',now()),
 p_to timestamptz default now()
) returns jsonb
language plpgsql stable security definer set search_path=''
as $dashboard$
declare v_result jsonb;
begin
 if auth.uid() is null then raise exception 'authentication_required' using errcode='42501'; end if;
 if not public.is_hotel_member(p_hotel_id) then raise exception 'hotel_membership_required' using errcode='42501'; end if;
 if p_from is null or p_to is null or p_to<=p_from or p_to-p_from>interval '366 days' then
  raise exception 'invalid_report_period' using errcode='22023';
 end if;
 select jsonb_build_object(
  'period_start',p_from,'period_end',p_to,
  'rooms_total',(select count(*) from public.hotel_rooms r where r.hotel_id=p_hotel_id and coalesce(r.is_active,true)),
  'rooms_occupied',(select count(*) from public.hotel_rooms r where r.hotel_id=p_hotel_id and r.operational_status='occupied' and coalesce(r.is_active,true)),
  'arrivals',(select count(*) from public.hotel_reservations r where r.hotel_id=p_hotel_id and r.check_in_date>=p_from::date and r.check_in_date<p_to::date and r.status in ('pending','confirmed','checked_in')),
  'departures',(select count(*) from public.hotel_reservations r where r.hotel_id=p_hotel_id and r.check_out_date>=p_from::date and r.check_out_date<p_to::date and r.status in ('checked_in','checked_out')),
  'reservations',(select count(*) from public.hotel_reservations r where r.hotel_id=p_hotel_id and r.created_at>=p_from and r.created_at<p_to),
  'guest_events',(select count(*) from public.hotel_guest_lifecycle_events e where e.hotel_id=p_hotel_id and e.occurred_at>=p_from and e.occurred_at<p_to),
  'folio_charges_paise',(select coalesce(sum(c.amount_paise),0) from public.hotel_guest_folio_charges c join public.hotel_guest_folios f on f.id=c.folio_id where f.hotel_id=p_hotel_id and c.created_at>=p_from and c.created_at<p_to),
  'folio_payments_paise',(select coalesce(sum(p.amount_paise),0) from public.hotel_guest_folio_payments p join public.hotel_guest_folios f on f.id=p.folio_id where f.hotel_id=p_hotel_id and p.received_at>=p_from and p.received_at<p_to),
  'open_folios',(select count(*) from public.hotel_guest_folios f where f.hotel_id=p_hotel_id and f.status='open'),
  'queued_notifications',(select count(*) from public.hotel_guest_notification_outbox n where n.hotel_id=p_hotel_id and n.status in ('queued','failed')),
  'recent_events',coalesce((select jsonb_agg(x) from(
   select jsonb_build_object('id',e.id,'event_type',e.event_type,'reservation_id',e.reservation_id,
    'guest_id',e.guest_id,'room_id',e.room_id,'details',e.details,'occurred_at',e.occurred_at) as x
   from public.hotel_guest_lifecycle_events e where e.hotel_id=p_hotel_id
   order by e.occurred_at desc limit 30
  ) q), '[]'::jsonb)
 ) into v_result;
 return v_result;
end;
$dashboard$;

revoke all on function public.hotel_record_guest_lifecycle_event(uuid,text,uuid,uuid,uuid,uuid,text,uuid,jsonb) from public,anon;
revoke all on function public.hotel_queue_guest_notification(uuid,text,text,text,uuid,uuid,uuid,jsonb) from public,anon;
revoke all on function public.hotel_guest_lifecycle_dashboard(uuid,timestamptz,timestamptz) from public,anon;
grant execute on function public.hotel_record_guest_lifecycle_event(uuid,text,uuid,uuid,uuid,uuid,text,uuid,jsonb) to authenticated;
grant execute on function public.hotel_queue_guest_notification(uuid,text,text,text,uuid,uuid,uuid,jsonb) to authenticated;
grant execute on function public.hotel_guest_lifecycle_dashboard(uuid,timestamptz,timestamptz) to authenticated;

commit;
