-- PR2A follow-up: keep physical room state synchronized with reservation allocation.
begin;

create or replace function public.hotel_sync_room_from_reservation()
returns trigger
language plpgsql
security definer
set search_path=''
as $$
declare
  v_room public.hotel_rooms;
  v_next_status text;
  v_next_housekeeping text;
begin
  if tg_op='UPDATE' and old.room_id is not null
     and (old.room_id is distinct from new.room_id or old.status in ('pending','confirmed','checked_in')
          and new.status in ('checked_out','cancelled','no_show')) then
    if old.status='checked_in' and new.status='checked_out' then
      update public.hotel_rooms
         set operational_status='cleaning',housekeeping_status='dirty',updated_at=now()
       where hotel_id=old.hotel_id and id=old.room_id;
    elsif old.status in ('pending','confirmed') then
      update public.hotel_rooms
         set operational_status='available',updated_at=now()
       where hotel_id=old.hotel_id and id=old.room_id and operational_status='reserved';
    end if;
  end if;

  if new.room_id is not null and new.status in ('pending','confirmed','checked_in') then
    select * into v_room from public.hotel_rooms
      where hotel_id=new.hotel_id and id=new.room_id for update;
    if not found then raise exception 'Assigned room does not exist in this hotel' using errcode='23503'; end if;

    if new.status in ('pending','confirmed') then
      if v_room.operational_status in ('maintenance','blocked','occupied','cleaning')
         or v_room.housekeeping_status in ('dirty','in_progress','out_of_order') then
        raise exception 'Room is not available for reservation' using errcode='23514';
      end if;
      v_next_status := 'reserved';
    else
      if v_room.operational_status in ('maintenance','blocked')
         or v_room.housekeeping_status in ('dirty','in_progress','out_of_order') then
        raise exception 'Room is not ready for check-in' using errcode='23514';
      end if;
      v_next_status := 'occupied';
    end if;
    update public.hotel_rooms set operational_status=v_next_status,updated_at=now()
      where hotel_id=new.hotel_id and id=new.room_id;
  end if;
  return new;
end;
$$;

drop trigger if exists hotel_reservation_room_state_sync on public.hotel_reservations;
create trigger hotel_reservation_room_state_sync
after insert or update of room_id,status on public.hotel_reservations
for each row execute function public.hotel_sync_room_from_reservation();

revoke all on function public.hotel_sync_room_from_reservation() from public,anon;

commit;
