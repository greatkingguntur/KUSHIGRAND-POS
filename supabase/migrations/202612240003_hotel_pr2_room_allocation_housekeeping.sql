-- PR2C migration: multi-room assignments, housekeeping tasks and maintenance work orders.
-- PR2C: multi-room allocation, housekeeping tasks and maintenance work orders.
begin;

create table if not exists public.hotel_reservation_room_allocations (
  id uuid primary key default gen_random_uuid(),
  hotel_id uuid not null references public.hotel_properties(id) on delete cascade,
  reservation_id uuid not null,
  room_id uuid not null,
  check_in_date date not null,
  check_out_date date not null,
  is_active boolean not null default true,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique(hotel_id,id),
  unique(hotel_id,reservation_id,room_id),
  foreign key(hotel_id,reservation_id) references public.hotel_reservations(hotel_id,id) on delete cascade,
  foreign key(hotel_id,room_id) references public.hotel_rooms(hotel_id,id) on delete restrict,
  check(check_out_date>check_in_date)
);

alter table public.hotel_reservation_room_allocations
  drop constraint if exists hotel_reservation_allocations_no_overlap;
alter table public.hotel_reservation_room_allocations
  add constraint hotel_reservation_allocations_no_overlap
  exclude using gist (
    hotel_id with =,
    room_id with =,
    daterange(check_in_date,check_out_date,'[)') with &&
  ) where (is_active);

create index if not exists hotel_reservation_allocations_reservation_idx
  on public.hotel_reservation_room_allocations(hotel_id,reservation_id);
create index if not exists hotel_reservation_allocations_room_dates_idx
  on public.hotel_reservation_room_allocations(hotel_id,room_id,check_in_date,check_out_date)
  where is_active;

create table if not exists public.hotel_housekeeping_tasks (
  id uuid primary key default gen_random_uuid(),
  hotel_id uuid not null references public.hotel_properties(id) on delete cascade,
  room_id uuid not null,
  task_type text not null default 'cleaning'
    check(task_type in ('cleaning','turnover','inspection','deep_clean','linen','other')),
  status text not null default 'open'
    check(status in ('open','assigned','in_progress','completed','cancelled')),
  priority text not null default 'normal'
    check(priority in ('low','normal','high','urgent')),
  title text not null check(char_length(trim(title)) between 2 and 160),
  notes text,
  assigned_staff_id uuid,
  due_at timestamptz,
  completed_at timestamptz,
  created_by uuid references auth.users(id) on delete set null,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique(hotel_id,id),
  foreign key(hotel_id,room_id) references public.hotel_rooms(hotel_id,id) on delete restrict,
  foreign key(hotel_id,assigned_staff_id) references public.hotel_staff_profiles(hotel_id,id) on delete restrict
);

create index if not exists hotel_housekeeping_queue_idx
  on public.hotel_housekeeping_tasks(hotel_id,status,priority,due_at);
create index if not exists hotel_housekeeping_room_idx
  on public.hotel_housekeeping_tasks(hotel_id,room_id,created_at desc);

create table if not exists public.hotel_maintenance_work_orders (
  id uuid primary key default gen_random_uuid(),
  hotel_id uuid not null references public.hotel_properties(id) on delete cascade,
  room_id uuid not null,
  work_order_number text not null,
  title text not null check(char_length(trim(title)) between 2 and 160),
  issue_description text not null,
  status text not null default 'open'
    check(status in ('open','in_progress','completed','cancelled')),
  priority text not null default 'normal'
    check(priority in ('low','normal','high','urgent')),
  assigned_staff_id uuid,
  estimated_cost numeric(12,2) not null default 0 check(estimated_cost>=0),
  actual_cost numeric(12,2) not null default 0 check(actual_cost>=0),
  resolution_notes text,
  opened_at timestamptz not null default now(),
  completed_at timestamptz,
  created_by uuid references auth.users(id) on delete set null,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique(hotel_id,id),
  unique(hotel_id,work_order_number),
  foreign key(hotel_id,room_id) references public.hotel_rooms(hotel_id,id) on delete restrict,
  foreign key(hotel_id,assigned_staff_id) references public.hotel_staff_profiles(hotel_id,id) on delete set null
);

create index if not exists hotel_maintenance_queue_idx
  on public.hotel_maintenance_work_orders(hotel_id,status,priority,opened_at desc);

alter table public.hotel_reservation_room_allocations enable row level security;
alter table public.hotel_housekeeping_tasks enable row level security;
alter table public.hotel_maintenance_work_orders enable row level security;

revoke all on public.hotel_reservation_room_allocations,public.hotel_housekeeping_tasks,public.hotel_maintenance_work_orders from anon;
grant select,insert,update,delete on public.hotel_reservation_room_allocations,public.hotel_housekeeping_tasks,public.hotel_maintenance_work_orders to authenticated;

do $$
declare t text;
begin
 foreach t in array array['hotel_reservation_room_allocations','hotel_housekeeping_tasks','hotel_maintenance_work_orders'] loop
  execute format('drop policy if exists %I on public.%I',t||'_member_read',t);
  execute format('create policy %I on public.%I for select to authenticated using(public.is_hotel_member(hotel_id))',t||'_member_read',t);
  execute format('drop policy if exists %I on public.%I',t||'_admin_manage',t);
  execute format('create policy %I on public.%I for all to authenticated using(public.has_hotel_admin_access(hotel_id)) with check(public.has_hotel_admin_access(hotel_id))',t||'_admin_manage',t);
 end loop;
end $$;

create or replace function public.hotel_sync_room_from_allocation()
returns trigger language plpgsql security definer set search_path=''
as $$
declare v_res public.hotel_reservations; v_room public.hotel_rooms;
begin
 if tg_op='DELETE' then
  select * into v_res from public.hotel_reservations where hotel_id=old.hotel_id and id=old.reservation_id;
  if v_res.id is not null and v_res.status in ('pending','confirmed') then
   update public.hotel_rooms set operational_status='available',updated_at=now()
    where hotel_id=old.hotel_id and id=old.room_id and operational_status='reserved';
  end if;
  return old;
 end if;
 select * into v_res from public.hotel_reservations where hotel_id=new.hotel_id and id=new.reservation_id;
 if not found then raise exception 'Reservation not found for room allocation' using errcode='23503'; end if;
 if new.check_in_date<>v_res.check_in_date or new.check_out_date<>v_res.check_out_date then
  raise exception 'Room allocation dates must match the reservation stay' using errcode='23514';
 end if;
 if v_res.status not in ('pending','confirmed','checked_in') then
  raise exception 'Closed reservation cannot receive room allocations' using errcode='23514';
 end if;
 select * into v_room from public.hotel_rooms where hotel_id=new.hotel_id and id=new.room_id for update;
 if not found then raise exception 'Room not found in this hotel' using errcode='23503'; end if;
 if exists(select 1 from public.hotel_reservations r where r.hotel_id=new.hotel_id and r.room_id=new.room_id
   and r.id<>new.reservation_id and r.status in ('pending','confirmed','checked_in')
   and daterange(r.check_in_date,r.check_out_date,'[)') && daterange(new.check_in_date,new.check_out_date,'[)'))
 then raise exception 'Room conflicts with another active reservation' using errcode='23P01'; end if;
 if exists(select 1 from public.hotel_reservation_room_allocations a where a.hotel_id=new.hotel_id and a.room_id=new.room_id and a.is_active and a.reservation_id<>new.reservation_id and daterange(a.check_in_date,a.check_out_date,'[)') && daterange(new.check_in_date,new.check_out_date,'[)')) then
  raise exception 'Room conflicts with another multi-room allocation' using errcode='23P01';
 end if;
 if v_res.status in ('pending','confirmed') then
  if v_room.operational_status in ('maintenance','blocked','occupied','cleaning')
    or v_room.housekeeping_status in ('dirty','in_progress','out_of_order') then
   raise exception 'Room is not ready for reservation' using errcode='23514';
  end if;
  update public.hotel_rooms set operational_status='reserved',updated_at=now() where hotel_id=new.hotel_id and id=new.room_id;
 else
  if v_room.operational_status in ('maintenance','blocked') or v_room.housekeeping_status in ('dirty','in_progress','out_of_order') then
   raise exception 'Room is not ready for check-in' using errcode='23514';
  end if;
  update public.hotel_rooms set operational_status='occupied',updated_at=now() where hotel_id=new.hotel_id and id=new.room_id;
 end if;
 return new;
end $$;

drop trigger if exists hotel_room_allocation_state_sync on public.hotel_reservation_room_allocations;
create trigger hotel_room_allocation_state_sync
after insert or update of room_id,check_in_date,check_out_date,is_active on public.hotel_reservation_room_allocations
for each row when (new.is_active) execute function public.hotel_sync_room_from_allocation();

drop trigger if exists hotel_room_allocation_state_release on public.hotel_reservation_room_allocations;
create trigger hotel_room_allocation_state_release
after delete on public.hotel_reservation_room_allocations
for each row execute function public.hotel_sync_room_from_allocation();

create or replace function public.hotel_sync_room_from_housekeeping()
returns trigger language plpgsql security definer set search_path=''
as $$
begin
 if new.status='in_progress' then
  update public.hotel_rooms set housekeeping_status='in_progress',operational_status=case when operational_status='available' then 'cleaning' else operational_status end,updated_at=now()
   where hotel_id=new.hotel_id and id=new.room_id;
 elsif new.status='completed' and new.task_type in ('cleaning','turnover','deep_clean') then
  update public.hotel_rooms set housekeeping_status='clean',operational_status=case when operational_status='cleaning' then 'available' else operational_status end,updated_at=now()
   where hotel_id=new.hotel_id and id=new.room_id;
 elsif new.status='completed' and new.task_type='inspection' then
  update public.hotel_rooms set housekeeping_status='inspected',operational_status=case when operational_status='cleaning' then 'available' else operational_status end,updated_at=now()
   where hotel_id=new.hotel_id and id=new.room_id;
 end if;
 if new.status='completed' and old.status is distinct from new.status then new.completed_at:=now(); end if;
 new.updated_at:=now();
 return new;
end $$;

drop trigger if exists hotel_housekeeping_room_state_sync on public.hotel_housekeeping_tasks;
create trigger hotel_housekeeping_room_state_sync
before insert or update of status,task_type on public.hotel_housekeeping_tasks
for each row execute function public.hotel_sync_room_from_housekeeping();

create or replace function public.hotel_sync_room_from_maintenance()
returns trigger language plpgsql security definer set search_path=''
as $$
begin
 if new.status in ('open','in_progress') then
  update public.hotel_rooms set operational_status='maintenance',updated_at=now()
   where hotel_id=new.hotel_id and id=new.room_id;
 elsif new.status='completed' then
  update public.hotel_rooms set operational_status='cleaning',housekeeping_status='dirty',updated_at=now()
   where hotel_id=new.hotel_id and id=new.room_id;
  new.completed_at:=coalesce(new.completed_at,now());
 end if;
 new.updated_at:=now();
 return new;
end $$;

drop trigger if exists hotel_maintenance_room_state_sync on public.hotel_maintenance_work_orders;
create trigger hotel_maintenance_room_state_sync
before insert or update of status on public.hotel_maintenance_work_orders
for each row execute function public.hotel_sync_room_from_maintenance();

revoke all on function public.hotel_sync_room_from_allocation() from public,anon;
revoke all on function public.hotel_sync_room_from_housekeeping() from public,anon;
revoke all on function public.hotel_sync_room_from_maintenance() from public,anon;


create or replace function public.hotel_assign_reservation_rooms(
 p_reservation_id uuid,
 p_room_ids uuid[]
) returns public.hotel_reservations
language plpgsql security invoker set search_path=''
as $hotel_assign$
declare
 v_res public.hotel_reservations;
 v_room_id uuid;
 v_room public.hotel_rooms;
 v_first_room uuid;
 v_result public.hotel_reservations;
begin
 select * into v_res from public.hotel_reservations where id=p_reservation_id for update;
 if not found then raise exception 'Reservation not found' using errcode='P0002'; end if;
 if not public.has_hotel_admin_access(v_res.hotel_id) then
  raise exception 'Hotel administrator access required' using errcode='42501';
 end if;
 if v_res.status not in ('pending','confirmed','checked_in') then
  raise exception 'Closed reservation cannot be allocated' using errcode='22023';
 end if;
 if coalesce(cardinality(p_room_ids),0)>v_res.rooms_count then
  raise exception 'Allocated rooms cannot exceed requested room count' using errcode='22023';
 end if;
 if coalesce(cardinality(p_room_ids),0)<>(select count(distinct x) from unnest(coalesce(p_room_ids,array[]::uuid[])) x) then
  raise exception 'Duplicate room IDs are not allowed' using errcode='22023';
 end if;
 delete from public.hotel_reservation_room_allocations
  where hotel_id=v_res.hotel_id and reservation_id=v_res.id;
 foreach v_room_id in array coalesce(p_room_ids,array[]::uuid[]) loop
  select * into v_room from public.hotel_rooms
   where hotel_id=v_res.hotel_id and id=v_room_id for update;
  if not found then raise exception 'Allocated room does not belong to this hotel' using errcode='23503'; end if;
  if v_room.room_type_id<>v_res.room_type_id then
   raise exception 'Allocated room type does not match reservation room type' using errcode='23514';
  end if;
  if exists(select 1 from public.hotel_reservations r where r.hotel_id=v_res.hotel_id
    and r.room_id=v_room_id and r.id<>v_res.id and r.status in ('pending','confirmed','checked_in')
    and daterange(r.check_in_date,r.check_out_date,'[)') && daterange(v_res.check_in_date,v_res.check_out_date,'[)')) then
   raise exception 'Room conflicts with another active reservation' using errcode='23P01';
  end if;
  if exists(select 1 from public.hotel_reservation_room_allocations a where a.hotel_id=v_res.hotel_id
    and a.room_id=v_room_id and a.reservation_id<>v_res.id and a.is_active
    and daterange(a.check_in_date,a.check_out_date,'[)') && daterange(v_res.check_in_date,v_res.check_out_date,'[)')) then
   raise exception 'Room conflicts with another multi-room allocation' using errcode='23P01';
  end if;
  if v_first_room is null then v_first_room:=v_room_id; end if;
 end loop;
 update public.hotel_reservations set room_id=v_first_room,updated_at=now()
  where id=v_res.id returning * into v_result;
 foreach v_room_id in array coalesce(p_room_ids,array[]::uuid[]) loop
  if v_room_id<>v_first_room then
   insert into public.hotel_reservation_room_allocations(
    hotel_id,reservation_id,room_id,check_in_date,check_out_date
   ) values(v_res.hotel_id,v_res.id,v_room_id,v_res.check_in_date,v_res.check_out_date);
  end if;
 end loop;
 return v_result;
end $hotel_assign$;
revoke all on function public.hotel_assign_reservation_rooms(uuid,uuid[]) from public,anon;
grant execute on function public.hotel_assign_reservation_rooms(uuid,uuid[]) to authenticated;

commit;
