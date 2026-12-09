begin;

create table if not exists public.hospitality_guest_stays (
  id uuid primary key default gen_random_uuid(),
  restaurant_id uuid not null references public.restaurants(id) on delete restrict,
  reservation_id uuid not null,
  room_id uuid not null,
  primary_guest_id uuid not null,
  status text not null default 'active' check (status in ('active','checked_out')),
  actual_check_in_at timestamptz not null,
  expected_check_out_at timestamptz not null,
  actual_check_out_at timestamptz,
  check_in_by uuid references auth.users(id) on delete set null,
  check_out_by uuid references auth.users(id) on delete set null,
  notes text,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (restaurant_id,id),
  unique (restaurant_id,reservation_id),
  constraint hospitality_stays_period_check check (expected_check_out_at > actual_check_in_at),
  constraint hospitality_stays_checkout_consistency check ((status='checked_out') = (actual_check_out_at is not null)),
  constraint hospitality_stays_reservation_fk foreign key (restaurant_id,reservation_id)
    references public.hospitality_reservations(restaurant_id,id) on delete restrict,
  constraint hospitality_stays_room_fk foreign key (restaurant_id,room_id)
    references public.hospitality_rooms(restaurant_id,id) on delete restrict,
  constraint hospitality_stays_guest_fk foreign key (restaurant_id,primary_guest_id)
    references public.hospitality_guests(restaurant_id,id) on delete restrict
);

create unique index if not exists hospitality_one_active_stay_per_room_idx
  on public.hospitality_guest_stays(restaurant_id,room_id) where status='active';
create index if not exists hospitality_guest_stays_guest_history_idx
  on public.hospitality_guest_stays(restaurant_id,primary_guest_id,actual_check_in_at desc);
create index if not exists hospitality_guest_stays_checkout_idx
  on public.hospitality_guest_stays(restaurant_id,expected_check_out_at) where status='active';

create table if not exists public.hospitality_stay_events (
  id uuid primary key default gen_random_uuid(),
  restaurant_id uuid not null references public.restaurants(id) on delete restrict,
  stay_id uuid not null,
  reservation_id uuid not null,
  actor_user_id uuid references auth.users(id) on delete set null,
  event_type text not null check (event_type in ('checked_in','checked_out','room_changed','stay_extended')),
  event_at timestamptz not null default now(),
  details jsonb not null default '{}'::jsonb check (jsonb_typeof(details)='object'),
  constraint hospitality_stay_events_stay_fk foreign key (restaurant_id,stay_id)
    references public.hospitality_guest_stays(restaurant_id,id) on delete restrict,
  constraint hospitality_stay_events_reservation_fk foreign key (restaurant_id,reservation_id)
    references public.hospitality_reservations(restaurant_id,id) on delete restrict
);
create index if not exists hospitality_stay_events_history_idx
  on public.hospitality_stay_events(restaurant_id,stay_id,event_at desc);

alter table public.hospitality_guest_stays enable row level security;
alter table public.hospitality_stay_events enable row level security;
revoke all on public.hospitality_guest_stays,public.hospitality_stay_events from anon,authenticated;
grant select,insert,update,delete on public.hospitality_guest_stays,public.hospitality_stay_events to service_role;

create or replace function public.hospitality_check_in_reservation(
  p_restaurant_id uuid,
  p_reservation_id uuid,
  p_actor_user_id uuid,
  p_actual_check_in_at timestamptz default now(),
  p_notes text default null
) returns public.hospitality_guest_stays
language plpgsql security definer set search_path=public,pg_temp
as $$
declare
  v_reservation public.hospitality_reservations%rowtype;
  v_room public.hospitality_rooms%rowtype;
  v_stay public.hospitality_guest_stays%rowtype;
begin
  if auth.role()<>'service_role' then raise exception 'trusted_service_required' using errcode='42501'; end if;
  if p_actual_check_in_at is null then raise exception 'invalid_check_in_time' using errcode='22023'; end if;
  select * into v_reservation from public.hospitality_reservations
    where restaurant_id=p_restaurant_id and id=p_reservation_id for update;
  if not found then raise exception 'reservation_not_found' using errcode='P0002'; end if;
  if v_reservation.status<>'confirmed' then raise exception 'reservation_not_checkin_eligible' using errcode='P0001'; end if;
  if v_reservation.check_out_at<=p_actual_check_in_at then raise exception 'checkout_must_be_after_checkin' using errcode='22023'; end if;
  select * into v_room from public.hospitality_rooms
    where restaurant_id=p_restaurant_id and id=v_reservation.room_id and is_active for update;
  if not found or v_room.status not in ('available','reserved') then
    raise exception 'room_not_checkin_eligible' using errcode='P0001';
  end if;
  if v_reservation.guest_count>v_room.capacity then raise exception 'room_capacity_exceeded' using errcode='22023'; end if;
  if exists(select 1 from public.hospitality_guest_stays s where s.restaurant_id=p_restaurant_id
    and s.room_id=v_room.id and s.status='active') then raise exception 'room_has_active_stay' using errcode='23505'; end if;
  if exists(select 1 from public.hospitality_reservations r where r.restaurant_id=p_restaurant_id
    and r.room_id=v_room.id and r.id<>v_reservation.id and r.status in ('pending','confirmed','checked_in')
    and tstzrange(r.check_in_at,r.check_out_at,'[)') && tstzrange(p_actual_check_in_at,v_reservation.check_out_at,'[)')) then
    raise exception 'room_already_reserved' using errcode='23P01';
  end if;
  insert into public.hospitality_guest_stays(restaurant_id,reservation_id,room_id,primary_guest_id,
    actual_check_in_at,expected_check_out_at,check_in_by,notes)
  values(p_restaurant_id,v_reservation.id,v_room.id,v_reservation.primary_guest_id,
    p_actual_check_in_at,v_reservation.check_out_at,p_actor_user_id,left(nullif(trim(coalesce(p_notes,'')),''),2000))
  returning * into v_stay;
  update public.hospitality_reservations set status='checked_in',updated_by=p_actor_user_id,updated_at=now()
    where restaurant_id=p_restaurant_id and id=v_reservation.id;
  update public.hospitality_rooms set status='occupied',updated_by=p_actor_user_id,updated_at=now()
    where restaurant_id=p_restaurant_id and id=v_room.id;
  insert into public.hospitality_stay_events(restaurant_id,stay_id,reservation_id,actor_user_id,event_type,details)
  values(p_restaurant_id,v_stay.id,v_reservation.id,p_actor_user_id,'checked_in',
    jsonb_build_object('room_id',v_room.id,'actual_check_in_at',p_actual_check_in_at,'expected_check_out_at',v_reservation.check_out_at));
  return v_stay;
end;
$$;

create or replace function public.hospitality_check_out_stay(
  p_restaurant_id uuid,
  p_stay_id uuid,
  p_actor_user_id uuid,
  p_actual_check_out_at timestamptz default now(),
  p_notes text default null
) returns public.hospitality_guest_stays
language plpgsql security definer set search_path=public,pg_temp
as $$
declare
  v_stay public.hospitality_guest_stays%rowtype;
  v_room public.hospitality_rooms%rowtype;
begin
  if auth.role()<>'service_role' then raise exception 'trusted_service_required' using errcode='42501'; end if;
  if p_actual_check_out_at is null then raise exception 'invalid_check_out_time' using errcode='22023'; end if;
  select * into v_stay from public.hospitality_guest_stays
    where restaurant_id=p_restaurant_id and id=p_stay_id for update;
  if not found then raise exception 'stay_not_found' using errcode='P0002'; end if;
  if v_stay.status<>'active' then raise exception 'stay_already_checked_out' using errcode='P0001'; end if;
  if p_actual_check_out_at<v_stay.actual_check_in_at then raise exception 'checkout_before_checkin' using errcode='22023'; end if;
  select * into v_room from public.hospitality_rooms
    where restaurant_id=p_restaurant_id and id=v_stay.room_id and is_active for update;
  if not found then raise exception 'stay_room_not_found' using errcode='P0002'; end if;
  update public.hospitality_guest_stays set status='checked_out',actual_check_out_at=p_actual_check_out_at,
    check_out_by=p_actor_user_id,notes=case when nullif(trim(coalesce(p_notes,'')),'') is null then notes
      else concat_ws(E'\n',notes,left(trim(p_notes),2000)) end,updated_at=now()
    where restaurant_id=p_restaurant_id and id=p_stay_id returning * into v_stay;
  update public.hospitality_reservations set status='checked_out',updated_by=p_actor_user_id,updated_at=now()
    where restaurant_id=p_restaurant_id and id=v_stay.reservation_id and status='checked_in';
  update public.hospitality_rooms set status='cleaning',updated_by=p_actor_user_id,updated_at=now()
    where restaurant_id=p_restaurant_id and id=v_stay.room_id;
  insert into public.hospitality_housekeeping_tasks(restaurant_id,room_id,task_type,status,due_at,notes,created_by,updated_by)
  values(p_restaurant_id,v_stay.room_id,'cleaning','pending',p_actual_check_out_at,
    'Automatic turnover task after guest checkout.',p_actor_user_id,p_actor_user_id);
  insert into public.hospitality_stay_events(restaurant_id,stay_id,reservation_id,actor_user_id,event_type,details)
  values(p_restaurant_id,v_stay.id,v_stay.reservation_id,p_actor_user_id,'checked_out',
    jsonb_build_object('room_id',v_stay.room_id,'actual_check_out_at',p_actual_check_out_at));
  return v_stay;
end;
$$;

revoke all on function public.hospitality_check_in_reservation(uuid,uuid,uuid,timestamptz,text) from public,anon,authenticated;
revoke all on function public.hospitality_check_out_stay(uuid,uuid,uuid,timestamptz,text) from public,anon,authenticated;
grant execute on function public.hospitality_check_in_reservation(uuid,uuid,uuid,timestamptz,text) to service_role;
grant execute on function public.hospitality_check_out_stay(uuid,uuid,uuid,timestamptz,text) to service_role;

commit;
