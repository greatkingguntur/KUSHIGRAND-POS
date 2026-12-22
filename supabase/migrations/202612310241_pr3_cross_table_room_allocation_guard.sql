-- PR3: serialize room allocation across single-room reservations and multi-room allocations.
-- The exclusion constraints protect each table independently. This trigger closes
-- the cross-table gap and serializes writers on the hotel room row, so Android,
-- Web, LAN and Cloud clients cannot claim the same room for overlapping stays.
begin;

create or replace function public.hotel_guard_reservation_allocation_overlap()
returns trigger
language plpgsql
security definer
set search_path=''
as $$
declare
  v_room public.hotel_rooms;
begin
  if new.room_id is null or new.status not in ('pending','confirmed','checked_in') then
    return new;
  end if;

  -- A row lock is the common serialization point shared with the allocation
  -- table trigger. Different reservations on different devices must wait here.
  select * into v_room
    from public.hotel_rooms
   where hotel_id=new.hotel_id and id=new.room_id
   for update;
  if not found then
    raise exception 'Assigned room does not exist in this hotel'
      using errcode='23503';
  end if;

  if exists (
    select 1
      from public.hotel_reservation_room_allocations a
     where a.hotel_id=new.hotel_id
       and a.room_id=new.room_id
       and a.is_active
       and a.reservation_id<>new.id
       and daterange(a.check_in_date,a.check_out_date,'[)')
           && daterange(new.check_in_date,new.check_out_date,'[)')
  ) then
    raise exception 'Room conflicts with another active room allocation'
      using errcode='23P01';
  end if;

  return new;
end;
$$;

drop trigger if exists hotel_reservation_cross_allocation_guard
  on public.hotel_reservations;
create trigger hotel_reservation_cross_allocation_guard
before insert or update of hotel_id,room_id,check_in_date,check_out_date,status
on public.hotel_reservations
for each row
execute function public.hotel_guard_reservation_allocation_overlap();

revoke all on function public.hotel_guard_reservation_allocation_overlap()
  from public, anon, authenticated;

commit;
