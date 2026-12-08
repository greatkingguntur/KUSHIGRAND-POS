begin;

create table if not exists public.hospitality_reservations (
  id uuid primary key default gen_random_uuid(),
  restaurant_id uuid not null references public.restaurants(id) on delete restrict,
  room_id uuid not null,
  booking_reference text not null,
  status text not null default 'confirmed'
    check (status in ('pending','confirmed','cancelled','checked_in','checked_out','no_show')),
  check_in_at timestamptz not null,
  check_out_at timestamptz not null,
  primary_guest_id uuid not null,
  guest_count integer not null default 1 check (guest_count between 1 and 50),
  special_requests text,
  advance_amount_paise bigint not null default 0 check (advance_amount_paise >= 0),
  advance_payment_mode text check (advance_payment_mode is null or advance_payment_mode in ('cash','upi','card')),
  advance_reference text,
  cancellation_reason text,
  cancelled_at timestamptz,
  created_by uuid references auth.users(id) on delete set null,
  updated_by uuid references auth.users(id) on delete set null,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (restaurant_id,id),
  unique (restaurant_id,booking_reference),
  constraint hospitality_reservations_room_same_tenant_fk
    foreign key (restaurant_id,room_id)
    references public.hospitality_rooms(restaurant_id,id) on delete restrict,
  constraint hospitality_reservations_primary_guest_same_tenant_fk
    foreign key (restaurant_id,primary_guest_id)
    references public.hospitality_guests(restaurant_id,id) on delete restrict,
  constraint hospitality_reservations_valid_period
    check (check_out_at > check_in_at),
  constraint hospitality_reservations_advance_mode_required
    check (advance_amount_paise = 0 or advance_payment_mode is not null)
);

create table if not exists public.hospitality_reservation_guests (
  restaurant_id uuid not null,
  reservation_id uuid not null,
  guest_id uuid not null,
  is_primary boolean not null default false,
  created_at timestamptz not null default now(),
  primary key (restaurant_id,reservation_id,guest_id),
  constraint hospitality_reservation_guests_reservation_fk
    foreign key (restaurant_id,reservation_id)
    references public.hospitality_reservations(restaurant_id,id) on delete cascade,
  constraint hospitality_reservation_guests_guest_fk
    foreign key (restaurant_id,guest_id)
    references public.hospitality_guests(restaurant_id,id) on delete restrict
);

create unique index if not exists hospitality_reservation_one_primary_guest_idx
  on public.hospitality_reservation_guests(restaurant_id,reservation_id) where is_primary;
create index if not exists hospitality_reservations_room_period_idx
  on public.hospitality_reservations(restaurant_id,room_id,check_in_at,check_out_at)
  where status in ('pending','confirmed','checked_in');
create index if not exists hospitality_reservations_tenant_dates_idx
  on public.hospitality_reservations(restaurant_id,check_in_at,check_out_at);
create index if not exists hospitality_reservations_primary_guest_idx
  on public.hospitality_reservations(restaurant_id,primary_guest_id,created_at desc);

alter table public.hospitality_reservations enable row level security;
alter table public.hospitality_reservation_guests enable row level security;
revoke all on public.hospitality_reservations,public.hospitality_reservation_guests from anon,authenticated;
grant select,insert,update,delete on public.hospitality_reservations,public.hospitality_reservation_guests to service_role;

-- Atomic room-level serialization prevents two concurrent requests from
-- reserving the same room for intersecting time windows.
create or replace function public.hospitality_create_reservation(
  p_restaurant_id uuid,
  p_room_id uuid,
  p_check_in_at timestamptz,
  p_check_out_at timestamptz,
  p_guest_ids uuid[],
  p_primary_guest_id uuid,
  p_special_requests text default null,
  p_advance_amount_paise bigint default 0,
  p_advance_payment_mode text default null,
  p_advance_reference text default null,
  p_created_by uuid default null
) returns public.hospitality_reservations
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_room public.hospitality_rooms%rowtype;
  v_reservation public.hospitality_reservations%rowtype;
  v_guest_count integer;
  v_reference text;
begin
  if p_check_in_at is null or p_check_out_at is null or p_check_out_at <= p_check_in_at then
    raise exception 'invalid_reservation_period' using errcode='22023';
  end if;
  if p_advance_amount_paise is null or p_advance_amount_paise < 0
     or (p_advance_amount_paise > 0 and p_advance_payment_mode not in ('cash','upi','card'))
     or (p_advance_payment_mode is not null and p_advance_payment_mode not in ('cash','upi','card')) then
    raise exception 'invalid_advance_payment' using errcode='22023';
  end if;
  if coalesce(array_length(p_guest_ids,1),0) < 1 or array_length(p_guest_ids,1) > 50
     or p_primary_guest_id is null or not (p_primary_guest_id = any(p_guest_ids)) then
    raise exception 'invalid_reservation_guests' using errcode='22023';
  end if;
  if (select count(distinct guest_id) from unnest(p_guest_ids) as guest_id) <> array_length(p_guest_ids,1) then
    raise exception 'duplicate_reservation_guest' using errcode='22023';
  end if;

  perform pg_advisory_xact_lock(hashtextextended(p_room_id::text,0));
  select * into v_room from public.hospitality_rooms
   where restaurant_id=p_restaurant_id and id=p_room_id and is_active for update;
  if not found or v_room.status in ('cleaning','maintenance','checkout_pending') then
    raise exception 'room_unavailable' using errcode='P0001';
  end if;

  if exists (
    select 1 from public.hospitality_reservations r
     where r.restaurant_id=p_restaurant_id and r.room_id=p_room_id
       and r.status in ('pending','confirmed','checked_in')
       and tstzrange(r.check_in_at,r.check_out_at,'[)') && tstzrange(p_check_in_at,p_check_out_at,'[)')
  ) then
    raise exception 'room_already_reserved' using errcode='23P01';
  end if;

  select count(*) into v_guest_count from public.hospitality_guests g
   where g.restaurant_id=p_restaurant_id and g.id=any(p_guest_ids) and g.is_active;
  if v_guest_count <> array_length(p_guest_ids,1) then
    raise exception 'guest_not_found_or_inactive' using errcode='23503';
  end if;

  v_reference := 'RSV-' || upper(substr(replace(gen_random_uuid()::text,'-',''),1,10));
  insert into public.hospitality_reservations(
    restaurant_id,room_id,booking_reference,status,check_in_at,check_out_at,
    primary_guest_id,guest_count,special_requests,advance_amount_paise,
    advance_payment_mode,advance_reference,created_by
  ) values (
    p_restaurant_id,p_room_id,v_reference,'confirmed',p_check_in_at,p_check_out_at,
    p_primary_guest_id,array_length(p_guest_ids,1),nullif(trim(p_special_requests),''),
    coalesce(p_advance_amount_paise,0),p_advance_payment_mode,
    nullif(trim(p_advance_reference),''),p_created_by
  ) returning * into v_reservation;

  insert into public.hospitality_reservation_guests(restaurant_id,reservation_id,guest_id,is_primary)
  select p_restaurant_id,v_reservation.id,guest_id,guest_id=p_primary_guest_id from unnest(p_guest_ids) as guest_id;

  return v_reservation;
end;
$$;

create or replace function public.hospitality_update_reservation(
  p_restaurant_id uuid,
  p_reservation_id uuid,
  p_check_in_at timestamptz,
  p_check_out_at timestamptz,
  p_room_id uuid,
  p_updated_by uuid default null
) returns public.hospitality_reservations
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_current public.hospitality_reservations%rowtype;
  v_room public.hospitality_rooms%rowtype;
  v_result public.hospitality_reservations%rowtype;
begin
  if p_check_in_at is null or p_check_out_at is null or p_check_out_at <= p_check_in_at then
    raise exception 'invalid_reservation_period' using errcode='22023';
  end if;
  select * into v_current from public.hospitality_reservations
   where restaurant_id=p_restaurant_id and id=p_reservation_id for update;
  if not found or v_current.status not in ('pending','confirmed') then
    raise exception 'reservation_not_modifiable' using errcode='P0001';
  end if;
  -- Acquire both room locks in a stable order to avoid cross-room move deadlocks.
  if p_room_id = v_current.room_id then
    perform pg_advisory_xact_lock(hashtextextended(p_room_id::text,0));
  elsif p_room_id::text < v_current.room_id::text then
    perform pg_advisory_xact_lock(hashtextextended(p_room_id::text,0));
    perform pg_advisory_xact_lock(hashtextextended(v_current.room_id::text,0));
  else
    perform pg_advisory_xact_lock(hashtextextended(v_current.room_id::text,0));
    perform pg_advisory_xact_lock(hashtextextended(p_room_id::text,0));
  end if;
  select * into v_room from public.hospitality_rooms
   where restaurant_id=p_restaurant_id and id=p_room_id and is_active for update;
  if not found or v_room.status in ('cleaning','maintenance','checkout_pending') then
    raise exception 'room_unavailable' using errcode='P0001';
  end if;
  if exists (
    select 1 from public.hospitality_reservations r
     where r.restaurant_id=p_restaurant_id and r.room_id=p_room_id
       and r.id<>p_reservation_id and r.status in ('pending','confirmed','checked_in')
       and tstzrange(r.check_in_at,r.check_out_at,'[)') && tstzrange(p_check_in_at,p_check_out_at,'[)')
  ) then raise exception 'room_already_reserved' using errcode='23P01'; end if;
  update public.hospitality_reservations set room_id=p_room_id,check_in_at=p_check_in_at,
    check_out_at=p_check_out_at,updated_by=p_updated_by,updated_at=now()
   where restaurant_id=p_restaurant_id and id=p_reservation_id returning * into v_result;
  return v_result;
end;
$$;

create or replace function public.hospitality_cancel_reservation(
  p_restaurant_id uuid,p_reservation_id uuid,p_reason text default null,p_updated_by uuid default null
) returns public.hospitality_reservations
language plpgsql security definer set search_path=public,pg_temp
as $$
declare v_result public.hospitality_reservations%rowtype;
begin
  update public.hospitality_reservations set status='cancelled',
    cancellation_reason=nullif(trim(p_reason),''),cancelled_at=now(),updated_by=p_updated_by,updated_at=now()
   where restaurant_id=p_restaurant_id and id=p_reservation_id and status in ('pending','confirmed')
   returning * into v_result;
  if not found then raise exception 'reservation_not_cancellable' using errcode='P0001'; end if;
  return v_result;
end;
$$;

revoke all on function public.hospitality_create_reservation(uuid,uuid,timestamptz,timestamptz,uuid[],uuid,text,bigint,text,text,uuid) from public,anon,authenticated;
revoke all on function public.hospitality_update_reservation(uuid,uuid,timestamptz,timestamptz,uuid,uuid) from public,anon,authenticated;
revoke all on function public.hospitality_cancel_reservation(uuid,uuid,text,uuid) from public,anon,authenticated;
grant execute on function public.hospitality_create_reservation(uuid,uuid,timestamptz,timestamptz,uuid[],uuid,text,bigint,text,text,uuid) to service_role;
grant execute on function public.hospitality_update_reservation(uuid,uuid,timestamptz,timestamptz,uuid,uuid) to service_role;
grant execute on function public.hospitality_cancel_reservation(uuid,uuid,text,uuid) to service_role;

comment on table public.hospitality_reservations is
  'Tenant-scoped room reservations. Confirmed bookings are protected by room-keyed transactional advisory locks in trusted RPCs.';
comment on table public.hospitality_reservation_guests is
  'Guest membership for room reservations; exactly one primary guest per reservation.';

commit;
