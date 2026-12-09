-- PR2 migration version is intentionally unique; the original 20261223 prefix collided with web POS QR ordering.
-- PR2A: Hotel room operations and reservations foundation.
begin;

create extension if not exists btree_gist;

create table if not exists public.hotel_guests (
  id uuid primary key default gen_random_uuid(),
  hotel_id uuid not null references public.hotel_properties(id) on delete cascade,
  full_name text not null check (char_length(trim(full_name)) between 1 and 160),
  email text,
  phone text,
  address text,
  city text,
  state text,
  country text not null default 'India',
  id_document_type text,
  id_document_reference text,
  notes text,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (hotel_id,id)
);

create index if not exists hotel_guests_phone_idx on public.hotel_guests(hotel_id,phone);
create index if not exists hotel_guests_name_idx on public.hotel_guests(hotel_id,lower(full_name));

create table if not exists public.hotel_reservations (
  id uuid primary key default gen_random_uuid(),
  hotel_id uuid not null references public.hotel_properties(id) on delete cascade,
  reservation_number text not null,
  guest_id uuid not null,
  room_id uuid,
  room_type_id uuid not null,
  tariff_id uuid,
  source text not null default 'walk_in'
    check (source in ('walk_in','phone','website','ota','corporate','other')),
  status text not null default 'confirmed'
    check (status in ('pending','confirmed','checked_in','checked_out','cancelled','no_show')),
  check_in_date date not null,
  check_out_date date not null,
  adults integer not null default 1 check (adults between 1 and 20),
  children integer not null default 0 check (children between 0 and 20),
  rooms_count integer not null default 1 check (rooms_count between 1 and 20),
  nightly_rate numeric(12,2) not null default 0 check (nightly_rate >= 0),
  discount_amount numeric(12,2) not null default 0 check (discount_amount >= 0),
  tax_amount numeric(12,2) not null default 0 check (tax_amount >= 0),
  total_amount numeric(12,2) not null default 0 check (total_amount >= 0),
  special_requests text,
  internal_notes text,
  booked_by uuid references auth.users(id) on delete set null,
  checked_in_at timestamptz,
  checked_out_at timestamptz,
  cancelled_at timestamptz,
  cancellation_reason text,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (hotel_id,id),
  unique (hotel_id,reservation_number),
  foreign key (hotel_id,guest_id) references public.hotel_guests(hotel_id,id) on delete restrict,
  foreign key (hotel_id,room_id) references public.hotel_rooms(hotel_id,id) on delete restrict,
  foreign key (hotel_id,room_type_id) references public.hotel_room_types(hotel_id,id) on delete restrict,
  foreign key (hotel_id,tariff_id) references public.hotel_tariffs(hotel_id,id) on delete restrict,
  check (check_out_date > check_in_date),
  check (adults + children > 0),
  check (discount_amount <= total_amount + discount_amount)
);

-- Prevent two active reservations from occupying the same physical room
-- for overlapping nights. Unassigned reservations are allowed until allocation.
alter table public.hotel_reservations
  drop constraint if exists hotel_reservations_room_dates_no_overlap;
alter table public.hotel_reservations
  add constraint hotel_reservations_room_dates_no_overlap
  exclude using gist (
    hotel_id with =,
    room_id with =,
    daterange(check_in_date,check_out_date,'[)') with &&
  )
  where (room_id is not null and status in ('pending','confirmed','checked_in'));

create index if not exists hotel_reservations_calendar_idx
  on public.hotel_reservations(hotel_id,check_in_date,check_out_date,status);
create index if not exists hotel_reservations_guest_idx
  on public.hotel_reservations(hotel_id,guest_id,created_at desc);
create index if not exists hotel_reservations_room_idx
  on public.hotel_reservations(hotel_id,room_id,check_in_date)
  where room_id is not null;

create table if not exists public.hotel_room_operation_events (
  id bigint generated always as identity primary key,
  hotel_id uuid not null references public.hotel_properties(id) on delete cascade,
  room_id uuid not null,
  reservation_id uuid,
  event_type text not null check (event_type in (
    'status_changed','housekeeping_changed','room_allocated','room_released',
    'checked_in','checked_out','maintenance_started','maintenance_completed'
  )),
  from_status text,
  to_status text,
  notes text,
  actor_user_id uuid references auth.users(id) on delete set null,
  created_at timestamptz not null default now(),
  foreign key (hotel_id,room_id) references public.hotel_rooms(hotel_id,id) on delete restrict,
  foreign key (hotel_id,reservation_id) references public.hotel_reservations(hotel_id,id) on delete set null
);

create index if not exists hotel_room_operation_events_recent_idx
  on public.hotel_room_operation_events(hotel_id,room_id,created_at desc);

alter table public.hotel_guests enable row level security;
alter table public.hotel_reservations enable row level security;
alter table public.hotel_room_operation_events enable row level security;

revoke all on public.hotel_guests,public.hotel_reservations,public.hotel_room_operation_events from anon;
grant select,insert,update,delete on public.hotel_guests,public.hotel_reservations,public.hotel_room_operation_events to authenticated;
grant usage,select on sequence public.hotel_room_operation_events_id_seq to authenticated;

drop policy if exists hotel_guests_member_read on public.hotel_guests;
create policy hotel_guests_member_read on public.hotel_guests
  for select to authenticated using (public.is_hotel_member(hotel_id));
drop policy if exists hotel_guests_admin_manage on public.hotel_guests;
create policy hotel_guests_admin_manage on public.hotel_guests
  for all to authenticated using (public.has_hotel_admin_access(hotel_id))
  with check (public.has_hotel_admin_access(hotel_id));

drop policy if exists hotel_reservations_member_read on public.hotel_reservations;
create policy hotel_reservations_member_read on public.hotel_reservations
  for select to authenticated using (public.is_hotel_member(hotel_id));
drop policy if exists hotel_reservations_admin_manage on public.hotel_reservations;
create policy hotel_reservations_admin_manage on public.hotel_reservations
  for all to authenticated using (public.has_hotel_admin_access(hotel_id))
  with check (public.has_hotel_admin_access(hotel_id));

drop policy if exists hotel_room_operation_events_member_read on public.hotel_room_operation_events;
create policy hotel_room_operation_events_member_read on public.hotel_room_operation_events
  for select to authenticated using (public.is_hotel_member(hotel_id));
drop policy if exists hotel_room_operation_events_admin_insert on public.hotel_room_operation_events;
create policy hotel_room_operation_events_admin_insert on public.hotel_room_operation_events
  for insert to authenticated with check (
    public.has_hotel_admin_access(hotel_id) and actor_user_id=(select auth.uid())
  );

-- Status changes are explicit and audited; room status follows the reservation lifecycle.
create or replace function public.hotel_transition_reservation(
  p_reservation_id uuid,
  p_target_status text,
  p_reason text default null
) returns public.hotel_reservations
language plpgsql
security invoker
set search_path=''
as $$
declare
  v_res public.hotel_reservations;
  v_room public.hotel_rooms;
  v_event text;
begin
  if p_target_status not in ('confirmed','checked_in','checked_out','cancelled','no_show') then
    raise exception 'Unsupported reservation status: %',p_target_status using errcode='22023';
  end if;

  select * into v_res from public.hotel_reservations
   where id=p_reservation_id for update;
  if not found then raise exception 'Reservation not found' using errcode='P0002'; end if;
  if not public.has_hotel_admin_access(v_res.hotel_id) then
    raise exception 'Hotel administrator access required' using errcode='42501';
  end if;

  if v_res.status='pending' and p_target_status not in ('confirmed','cancelled','no_show') then
    raise exception 'Pending reservations must be confirmed or closed first' using errcode='22023';
  elsif v_res.status='confirmed' and p_target_status not in ('checked_in','cancelled','no_show') then
    raise exception 'Confirmed reservations can be checked in, cancelled or marked no-show' using errcode='22023';
  elsif v_res.status='checked_in' and p_target_status <> 'checked_out' then
    raise exception 'Checked-in reservations can only be checked out' using errcode='22023';
  else
    if v_res.status in ('checked_out','cancelled','no_show') then
      raise exception 'Closed reservations cannot change status' using errcode='22023';
    end if;
  end if;

  if p_target_status='checked_in' and v_res.room_id is null then
    raise exception 'Allocate a room before check-in' using errcode='22023';
  end if;

  if v_res.room_id is not null then
    select * into v_room from public.hotel_rooms
      where id=v_res.room_id and hotel_id=v_res.hotel_id for update;
    if p_target_status='checked_in' then
      if v_room.operational_status in ('maintenance','blocked') or v_room.housekeeping_status in ('dirty','in_progress','out_of_order') then
        raise exception 'Room is not ready for check-in' using errcode='22023';
      end if;
      update public.hotel_rooms set operational_status='occupied',updated_at=now()
       where id=v_room.id;
      v_event := 'checked_in';
    elsif p_target_status in ('checked_out','cancelled','no_show') then
      if v_res.status='checked_in' then
        update public.hotel_rooms set operational_status='cleaning',housekeeping_status='dirty',updated_at=now()
         where id=v_room.id;
      elsif v_res.status in ('pending','confirmed') then
        update public.hotel_rooms set operational_status='available',updated_at=now()
         where id=v_room.id and operational_status='reserved';
      end if;
      v_event := case when p_target_status='checked_out' then 'checked_out' else 'room_released' end;
    end if;
    if v_event is not null then
      insert into public.hotel_room_operation_events(
        hotel_id,room_id,reservation_id,event_type,from_status,to_status,notes,actor_user_id
      ) values (
        v_res.hotel_id,v_room.id,v_res.id,v_event,v_room.operational_status,
        (select operational_status from public.hotel_rooms where id=v_room.id),
        nullif(trim(p_reason),''),(select auth.uid())
      );
    end if;
  end if;

  update public.hotel_reservations
     set status=p_target_status,
         checked_in_at=case when p_target_status='checked_in' then now() else checked_in_at end,
         checked_out_at=case when p_target_status='checked_out' then now() else checked_out_at end,
         cancelled_at=case when p_target_status='cancelled' then now() else cancelled_at end,
         cancellation_reason=case when p_target_status='cancelled' then nullif(trim(p_reason),'') else cancellation_reason end,
         updated_at=now()
   where id=v_res.id returning * into v_res;
  return v_res;
end;
$$;

revoke all on function public.hotel_transition_reservation(uuid,text,text) from public,anon;
grant execute on function public.hotel_transition_reservation(uuid,text,text) to authenticated;

commit;
