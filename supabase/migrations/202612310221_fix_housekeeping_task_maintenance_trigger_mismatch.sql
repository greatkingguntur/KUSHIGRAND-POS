-- Repair a misbound maintenance trigger that references maintenance-only fields
-- while a hotel_housekeeping_tasks row is being inserted or updated.
begin;

do $repair$
declare
  v_trigger record;
begin
  for v_trigger in
    select t.tgname
      from pg_trigger t
      join pg_class c on c.oid = t.tgrelid
      join pg_namespace n on n.oid = c.relnamespace
      join pg_proc p on p.oid = t.tgfoid
     where n.nspname = 'public'
       and c.relname = 'hotel_housekeeping_tasks'
       and not t.tgisinternal
       and pg_get_functiondef(p.oid) ilike '%issue_description%'
  loop
    execute format('drop trigger %I on public.hotel_housekeeping_tasks', v_trigger.tgname);
  end loop;
end;
$repair$;

-- Re-establish the intended housekeeping room-state synchronizer.
create or replace function public.hotel_sync_room_from_housekeeping()
returns trigger
language plpgsql
security definer
set search_path = ''
as $function$
begin
  if new.status = 'in_progress' then
    update public.hotel_rooms
       set housekeeping_status = 'in_progress',
           operational_status = case
             when operational_status = 'available' then 'cleaning'
             else operational_status
           end,
           updated_at = now()
     where hotel_id = new.hotel_id and id = new.room_id;
  elsif new.status = 'completed'
        and new.task_type in ('cleaning','turnover','deep_clean') then
    update public.hotel_rooms
       set housekeeping_status = 'clean',
           operational_status = case
             when operational_status = 'cleaning' then 'available'
             else operational_status
           end,
           updated_at = now()
     where hotel_id = new.hotel_id and id = new.room_id;
  elsif new.status = 'completed' and new.task_type = 'inspection' then
    update public.hotel_rooms
       set housekeeping_status = 'inspected',
           operational_status = case
             when operational_status = 'cleaning' then 'available'
             else operational_status
           end,
           updated_at = now()
     where hotel_id = new.hotel_id and id = new.room_id;
  end if;

  if new.status = 'completed' and old.status is distinct from new.status then
    new.completed_at := now();
  end if;
  new.updated_at := now();
  return new;
end;
$function$;

drop trigger if exists hotel_housekeeping_room_state_sync
  on public.hotel_housekeeping_tasks;
create trigger hotel_housekeeping_room_state_sync
before insert or update of status, task_type
on public.hotel_housekeeping_tasks
for each row
execute function public.hotel_sync_room_from_housekeeping();

-- The cleanup above also removes the housekeeping audit trigger because its
-- shared audit function contains maintenance-only field references. Restore it.
drop trigger if exists hotel_housekeeping_event_audit
  on public.hotel_housekeeping_tasks;
create trigger hotel_housekeeping_event_audit
after insert or update of status
on public.hotel_housekeeping_tasks
for each row
execute function public.hotel_audit_room_task_change();

revoke all on function public.hotel_sync_room_from_housekeeping()
  from public, anon;

commit;
