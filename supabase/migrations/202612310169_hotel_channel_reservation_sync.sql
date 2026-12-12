-- HCM-PR3: idempotent external reservation ingestion and retry queue.
begin;

create table if not exists public.hotel_external_reservations (
  id uuid primary key default gen_random_uuid(),
  hotel_id uuid not null references public.hotel_properties(id) on delete cascade,
  connection_id uuid not null,
  provider text not null check (provider in ('booking_com','expedia','agoda')),
  external_reservation_id text not null check (char_length(trim(external_reservation_id)) between 1 and 200),
  reservation_id uuid not null,
  external_status text not null default 'confirmed' check (external_status in ('pending','confirmed','cancelled')),
  last_event_id uuid,
  external_payload jsonb not null default '{}'::jsonb check (jsonb_typeof(external_payload)='object'),
  last_synced_at timestamptz,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (hotel_id,id),
  unique (hotel_id,connection_id,external_reservation_id),
  unique (hotel_id,reservation_id),
  foreign key (hotel_id,connection_id) references public.hotel_channel_connections(hotel_id,id) on delete cascade,
  foreign key (hotel_id,reservation_id) references public.hotel_reservations(hotel_id,id) on delete cascade
);

create table if not exists public.integration_webhook_events (
  id uuid primary key default gen_random_uuid(),
  hotel_id uuid not null references public.hotel_properties(id) on delete cascade,
  connection_id uuid not null,
  provider text not null check (provider in ('booking_com','expedia','agoda')),
  provider_event_id text not null check (char_length(trim(provider_event_id)) between 1 and 200),
  event_type text not null check (event_type in ('reservation.created','reservation.modified','reservation.cancelled')),
  payload jsonb not null check (jsonb_typeof(payload)='object'),
  status text not null default 'pending' check (status in ('pending','processing','processed','failed')),
  attempts integer not null default 0 check (attempts between 0 and 1000),
  last_error text,
  received_at timestamptz not null default now(),
  processed_at timestamptz,
  updated_at timestamptz not null default now(),
  unique (connection_id,provider_event_id),
  unique (hotel_id,id),
  foreign key (hotel_id,connection_id) references public.hotel_channel_connections(hotel_id,id) on delete cascade
);

create table if not exists public.integration_sync_jobs (
  id uuid primary key default gen_random_uuid(),
  hotel_id uuid not null references public.hotel_properties(id) on delete cascade,
  event_id uuid not null,
  connection_id uuid not null,
  status text not null default 'queued' check (status in ('queued','processing','succeeded','retry','dead_letter')),
  attempts integer not null default 0 check (attempts between 0 and 1000),
  next_attempt_at timestamptz not null default now(),
  last_error text,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (event_id),
  foreign key (hotel_id,event_id) references public.integration_webhook_events(hotel_id,id) on delete cascade,
  foreign key (hotel_id,connection_id) references public.hotel_channel_connections(hotel_id,id) on delete cascade
);

create table if not exists public.hotel_channel_notifications (
  id uuid primary key default gen_random_uuid(),
  hotel_id uuid not null references public.hotel_properties(id) on delete cascade,
  reservation_id uuid not null,
  event_id uuid not null,
  audience text not null check (audience in ('reception','housekeeping')),
  notification_type text not null,
  title text not null,
  message text not null,
  read_at timestamptz,
  created_at timestamptz not null default now(),
  unique (event_id,audience),
  foreign key (hotel_id,reservation_id) references public.hotel_reservations(hotel_id,id) on delete cascade,
  foreign key (hotel_id,event_id) references public.integration_webhook_events(hotel_id,id) on delete cascade
);

create index if not exists hotel_external_reservations_lookup_idx
  on public.hotel_external_reservations(hotel_id,connection_id,external_reservation_id);
create index if not exists integration_webhook_events_retry_idx
  on public.integration_webhook_events(hotel_id,status,received_at desc);
create index if not exists integration_sync_jobs_due_idx
  on public.integration_sync_jobs(status,next_attempt_at) where status in ('queued','retry');
create index if not exists hotel_channel_notifications_inbox_idx
  on public.hotel_channel_notifications(hotel_id,audience,created_at desc);

alter table public.hotel_external_reservations enable row level security;
alter table public.integration_webhook_events enable row level security;
alter table public.integration_sync_jobs enable row level security;
alter table public.hotel_channel_notifications enable row level security;
revoke all on public.hotel_external_reservations,public.integration_webhook_events,public.integration_sync_jobs,public.hotel_channel_notifications from anon,authenticated;
grant all on public.hotel_external_reservations,public.integration_webhook_events,public.integration_sync_jobs,public.hotel_channel_notifications to service_role;

create policy hotel_external_reservations_admin_read on public.hotel_external_reservations
 for select to authenticated using(public.has_hotel_admin_access(hotel_id));
create policy integration_webhook_events_admin_read on public.integration_webhook_events
 for select to authenticated using(public.has_hotel_admin_access(hotel_id));
create policy integration_sync_jobs_admin_read on public.integration_sync_jobs
 for select to authenticated using(public.has_hotel_admin_access(hotel_id));
create policy hotel_channel_notifications_member_read on public.hotel_channel_notifications
 for select to authenticated using(public.is_hotel_member(hotel_id));
create policy hotel_channel_notifications_member_update on public.hotel_channel_notifications
 for update to authenticated using(public.is_hotel_member(hotel_id)) with check(public.is_hotel_member(hotel_id));

create or replace function public.hotel_process_channel_reservation_event(
 p_connection_id uuid,
 p_provider_event_id text,
 p_event_type text,
 p_payload jsonb,
 p_actor_user_id uuid default null
) returns jsonb
language plpgsql security definer set search_path=''
as $function$
declare
 v_connection public.hotel_channel_connections%rowtype;
 v_event public.integration_webhook_events%rowtype;
 v_external public.hotel_external_reservations%rowtype;
 v_guest public.hotel_guests%rowtype;
 v_reservation public.hotel_reservations%rowtype;
 v_room_type uuid;
 v_external_reservation_id text;
 v_name text;
 v_email text;
 v_phone text;
 v_checkin date;
 v_checkout date;
 v_adults integer;
 v_children integer;
 v_rooms integer;
 v_rate numeric(12,2);
 v_status text;
 v_reservation_number text;
 v_action text;
 v_attempt integer;
 v_error text;
begin
 if p_connection_id is null or nullif(trim(p_provider_event_id),'') is null
   or p_event_type is null or p_event_type not in ('reservation.created','reservation.modified','reservation.cancelled')
   or coalesce(jsonb_typeof(p_payload),'null')<>'object' then
  raise exception 'Invalid channel reservation event envelope' using errcode='22023';
 end if;

 select * into v_connection from public.hotel_channel_connections where id=p_connection_id;
 if not found then raise exception 'Channel connection not found' using errcode='P0002'; end if;

 insert into public.integration_webhook_events(hotel_id,connection_id,provider,provider_event_id,event_type,payload,status)
 values(v_connection.hotel_id,v_connection.id,v_connection.provider,p_provider_event_id,p_event_type,p_payload,'processing')
 on conflict(connection_id,provider_event_id) do nothing
 returning * into v_event;

 if v_event.id is null then
  select * into v_event from public.integration_webhook_events
   where connection_id=v_connection.id and provider_event_id=p_provider_event_id for update;
  if v_event.hotel_id<>v_connection.hotel_id or v_event.connection_id<>v_connection.id then
   raise exception 'Webhook event identifier is already used by another channel connection' using errcode='23505';
  end if;
  if v_event.status='processed' then
   return jsonb_build_object('ok',true,'duplicate',true,'event_id',v_event.id,'reservation_id',
    (select reservation_id from public.hotel_external_reservations where hotel_id=v_event.hotel_id and last_event_id=v_event.id));
  end if;
  update public.integration_webhook_events set status='processing',attempts=attempts+1,last_error=null,updated_at=now()
   where id=v_event.id returning * into v_event;
 else
  update public.integration_webhook_events set attempts=1 where id=v_event.id returning * into v_event;
 end if;

 insert into public.integration_sync_jobs(hotel_id,event_id,connection_id,status,attempts,next_attempt_at)
 values(v_connection.hotel_id,v_event.id,v_connection.id,'processing',v_event.attempts,now())
 on conflict(event_id) do update set status='processing',attempts=integration_sync_jobs.attempts+1,last_error=null,updated_at=now();

 begin
  v_external_reservation_id:=nullif(trim(p_payload->>'external_reservation_id'),'');
  if v_external_reservation_id is null then raise exception 'External reservation reference is required'; end if;

  select * into v_external from public.hotel_external_reservations
   where hotel_id=v_connection.hotel_id and connection_id=v_connection.id
     and external_reservation_id=v_external_reservation_id for update;

  if p_event_type='reservation.cancelled' then
   if v_external.id is null then raise exception 'Cannot cancel an external reservation that has not been imported'; end if;
   update public.hotel_reservations set status='cancelled',cancelled_at=coalesce(cancelled_at,now()),
     cancellation_reason=coalesce(nullif(trim(p_payload->>'cancellation_reason'),''),'Cancelled by external booking channel'),
     updated_at=now()
    where hotel_id=v_connection.hotel_id and id=v_external.reservation_id
      and status in ('pending','confirmed') returning * into v_reservation;
   if not found then
    select * into v_reservation from public.hotel_reservations
     where hotel_id=v_connection.hotel_id and id=v_external.reservation_id;
    if v_reservation.status<>'cancelled' then raise exception 'Checked-in or closed reservations cannot be cancelled by channel sync'; end if;
   end if;
   update public.hotel_rooms set operational_status='available',updated_at=now()
    where hotel_id=v_connection.hotel_id and operational_status='reserved'
      and id in (select room_id from public.hotel_reservation_room_allocations
        where hotel_id=v_connection.hotel_id and reservation_id=v_external.reservation_id and is_active);
   update public.hotel_reservation_room_allocations set is_active=false,updated_at=now()
    where hotel_id=v_connection.hotel_id and reservation_id=v_external.reservation_id and is_active;
   if v_reservation.room_id is not null then
    update public.hotel_rooms set operational_status='available',updated_at=now()
     where hotel_id=v_connection.hotel_id and id=v_reservation.room_id and operational_status='reserved';
   end if;
   update public.hotel_external_reservations set external_status='cancelled',last_event_id=v_event.id,
    external_payload=p_payload,last_synced_at=now(),updated_at=now() where id=v_external.id;
   v_action:='cancelled';
  else
   v_name:=nullif(trim(p_payload#>>'{guest,full_name}'),'');
   if v_name is null then raise exception 'Guest full name is required'; end if;
   v_email:=nullif(lower(trim(p_payload#>>'{guest,email}')),'');
   v_phone:=nullif(trim(p_payload#>>'{guest,phone}'),'');
   v_checkin:=(p_payload->>'check_in_date')::date;
   v_checkout:=(p_payload->>'check_out_date')::date;
   if v_checkout<=v_checkin then raise exception 'Check-out date must be after check-in date'; end if;
   v_adults:=greatest(1,least(20,coalesce(nullif(p_payload->>'adults','')::integer,1)));
   v_children:=greatest(0,least(20,coalesce(nullif(p_payload->>'children','')::integer,0)));
   if v_adults+v_children=0 then raise exception 'At least one guest is required'; end if;
   v_rooms:=greatest(1,least(20,coalesce(nullif(p_payload->>'rooms_count','')::integer,1)));
   v_rate:=greatest(0,coalesce(nullif(p_payload->>'nightly_rate','')::numeric,0));
   select room_type_id into v_room_type from public.hotel_channel_room_mappings
    where hotel_id=v_connection.hotel_id and connection_id=v_connection.id
      and external_room_type_id=trim(p_payload->>'external_room_type_id');
   if v_room_type is null then raise exception 'External room type is not mapped to a Funtastik room type'; end if;

   select * into v_guest from public.hotel_guests
    where hotel_id=v_connection.hotel_id and archived_at is null and merged_into_guest_id is null and
     ((v_email is not null and lower(email)=v_email) or (v_phone is not null and phone=v_phone))
    order by case when v_email is not null and lower(email)=v_email then 0 else 1 end,created_at
    limit 1 for update;
   if v_guest.id is null then
    insert into public.hotel_guests(hotel_id,full_name,email,phone,profile_source)
     values(v_connection.hotel_id,v_name,v_email,v_phone,'import') returning * into v_guest;
   else
    update public.hotel_guests set full_name=v_name,email=coalesce(v_email,email),phone=coalesce(v_phone,phone),updated_at=now()
     where id=v_guest.id returning * into v_guest;
   end if;

   if v_external.id is null then
    v_reservation_number:='OTA-'||upper(left(replace(v_connection.provider,'_',''),5))||'-'||upper(substr(md5(v_external_reservation_id),1,12));
    insert into public.hotel_reservations(hotel_id,reservation_number,guest_id,room_type_id,source,status,
      check_in_date,check_out_date,adults,children,rooms_count,nightly_rate,total_amount,special_requests,booked_by)
    values(v_connection.hotel_id,v_reservation_number,v_guest.id,v_room_type,'ota','confirmed',
      v_checkin,v_checkout,v_adults,v_children,v_rooms,v_rate,
      v_rate*v_rooms*(v_checkout-v_checkin),nullif(trim(p_payload->>'special_requests'),''),p_actor_user_id)
    returning * into v_reservation;
    insert into public.hotel_external_reservations(hotel_id,connection_id,provider,external_reservation_id,
      reservation_id,external_status,last_event_id,external_payload,last_synced_at)
    values(v_connection.hotel_id,v_connection.id,v_connection.provider,v_external_reservation_id,
      v_reservation.id,'confirmed',v_event.id,p_payload,now()) returning * into v_external;
    v_action:='created';
   else
    update public.hotel_reservations set guest_id=v_guest.id,room_type_id=v_room_type,
      check_in_date=v_checkin,check_out_date=v_checkout,adults=v_adults,children=v_children,rooms_count=v_rooms,
      nightly_rate=v_rate,total_amount=v_rate*v_rooms*(v_checkout-v_checkin),
      special_requests=nullif(trim(p_payload->>'special_requests'),''),updated_at=now()
     where hotel_id=v_connection.hotel_id and id=v_external.reservation_id
       and status in ('pending','confirmed') returning * into v_reservation;
    if not found then raise exception 'Only pending or confirmed reservations can be modified by channel sync'; end if;
    update public.hotel_external_reservations set external_status='confirmed',last_event_id=v_event.id,
      external_payload=p_payload,last_synced_at=now(),updated_at=now() where id=v_external.id returning * into v_external;
    v_action:='modified';
   end if;
  end if;

  if v_action in ('created','modified','cancelled') then
   insert into public.hotel_channel_notifications(hotel_id,reservation_id,event_id,audience,notification_type,title,message)
   values
    (v_connection.hotel_id,v_reservation.id,v_event.id,'reception',v_action,'Channel reservation '||v_action,
     'External booking '||v_external_reservation_id||' was '||v_action||'.'),
    (v_connection.hotel_id,v_reservation.id,v_event.id,'housekeeping',v_action,'Housekeeping reservation update',
     'Stay dates or status changed for external booking '||v_external_reservation_id||'.')
   on conflict(event_id,audience) do nothing;
  end if;

  update public.integration_webhook_events set status='processed',last_error=null,processed_at=now(),updated_at=now()
   where id=v_event.id;
  update public.integration_sync_jobs set status='succeeded',last_error=null,updated_at=now()
   where event_id=v_event.id;
  insert into public.integration_sync_logs(hotel_id,connection_id,provider,event_type,status,message,details,actor_user_id)
   values(v_connection.hotel_id,v_connection.id,v_connection.provider,p_event_type,'success',
    'External reservation synchronized.',jsonb_build_object('external_reservation_id',v_external_reservation_id,'action',v_action),p_actor_user_id);
  return jsonb_build_object('ok',true,'duplicate',false,'action',v_action,'event_id',v_event.id,
   'reservation_id',v_reservation.id,'guest_id',v_reservation.guest_id);
 exception when others then
  get stacked diagnostics v_error=message_text;
  update public.integration_webhook_events set status='failed',last_error=left(v_error,1000),updated_at=now()
   where id=v_event.id;
  update public.integration_sync_jobs set status=case when attempts>=8 then 'dead_letter' else 'retry' end,
   last_error=left(v_error,1000),next_attempt_at=now()+make_interval(secs=>least(3600,30*(2^least(attempts,7))::integer)),updated_at=now()
   where event_id=v_event.id;
  insert into public.integration_sync_logs(hotel_id,connection_id,provider,event_type,status,message,details,actor_user_id)
   values(v_connection.hotel_id,v_connection.id,v_connection.provider,p_event_type,'error',
    'External reservation synchronization failed.',jsonb_build_object('error',left(v_error,1000),'event_id',v_event.id),p_actor_user_id);
  return jsonb_build_object('ok',false,'event_id',v_event.id,'error',left(v_error,1000));
 end;
end;
$function$;

revoke all on function public.hotel_process_channel_reservation_event(uuid,text,text,jsonb,uuid) from public,anon,authenticated;
grant execute on function public.hotel_process_channel_reservation_event(uuid,text,text,jsonb,uuid) to service_role;

commit;
notify pgrst,'reload schema';
