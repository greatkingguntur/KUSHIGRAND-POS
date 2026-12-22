-- PR2 completion: server-enforced readiness, checkout turnover, task scheduling
-- and a tenant-scoped overdue queue. Existing hotel cloud-change triggers
-- publish task and room mutations to the shared restaurant sync feed.
begin;

create or replace function public.hotel_guard_room_availability()
returns trigger language plpgsql security definer set search_path=''
as $guard$
declare v_latest_cleaning timestamptz; v_latest_pass timestamptz;
begin
  if tg_op='UPDATE' and new.operational_status='available'
     and (old.operational_status is distinct from new.operational_status
          or old.housekeeping_status is distinct from new.housekeeping_status) then
    if coalesce(new.housekeeping_status,'') not in ('inspected','ready') then
      raise exception 'Room cannot become available before housekeeping inspection' using errcode='23514';
    end if;
    if exists(select 1 from public.hotel_maintenance_work_orders m
      where m.hotel_id=new.hotel_id and m.room_id=new.id and m.status in ('open','in_progress')) then
      raise exception 'Room cannot become available while maintenance is open' using errcode='23514';
    end if;
    if exists(select 1 from public.hotel_guest_stays s
      where s.hotel_id=new.hotel_id and s.room_id=new.id and s.status='active') then
      raise exception 'Room cannot become available while a guest stay is active' using errcode='23514';
    end if;
    select max(t.completed_at) into v_latest_cleaning
      from public.hotel_housekeeping_tasks t
     where t.hotel_id=new.hotel_id and t.room_id=new.id
       and t.task_type in ('cleaning','turnover','deep_clean') and t.status='completed';
    select max(i.inspected_at) into v_latest_pass
      from public.hotel_housekeeping_inspections i
     where i.hotel_id=new.hotel_id and i.room_id=new.id and i.result='passed';
    if v_latest_cleaning is not null and (v_latest_pass is null or v_latest_pass<v_latest_cleaning) then
      raise exception 'Room cannot become available until its latest cleaning task passes inspection' using errcode='23514';
    end if;
  end if;
  return new;
end;
$guard$;
drop trigger if exists hotel_room_availability_guard on public.hotel_rooms;
create trigger hotel_room_availability_guard
before update of operational_status,housekeeping_status on public.hotel_rooms
for each row execute function public.hotel_guard_room_availability();
revoke all on function public.hotel_guard_room_availability() from public,anon,authenticated;

create or replace function public.hotel_validate_housekeeping_task_transition()
returns trigger language plpgsql set search_path=''
as $transition$
begin
  if tg_op='UPDATE' and old.status is distinct from new.status and not (
    (old.status='open' and new.status in ('assigned','in_progress','cancelled')) or
    (old.status='assigned' and new.status in ('open','in_progress','cancelled')) or
    (old.status='in_progress' and new.status in ('paused','completed','cancelled')) or
    (old.status='paused' and new.status in ('in_progress','completed','cancelled')) or
    (old.status='completed' and new.status='open') or
    (old.status='cancelled' and new.status='open')
  ) then
    raise exception 'Invalid housekeeping task status transition: % -> %',old.status,new.status using errcode='55000';
  end if;
  if new.status='completed' then new.completed_at:=coalesce(new.completed_at,now());
  else new.completed_at:=null; end if;
  new.updated_at:=now();
  return new;
end;
$transition$;
drop trigger if exists hotel_housekeeping_task_transition_guard on public.hotel_housekeeping_tasks;
create trigger hotel_housekeeping_task_transition_guard
before insert or update of status,completed_at on public.hotel_housekeeping_tasks
for each row execute function public.hotel_validate_housekeeping_task_transition();
revoke all on function public.hotel_validate_housekeeping_task_transition() from public,anon;

create or replace function public.hotel_create_turnover_after_checkout()
returns trigger language plpgsql security definer set search_path=''
as $turnover$
begin
  if new.event_type<>'checked_out' then return new; end if;
  perform 1 from public.hotel_rooms where hotel_id=new.hotel_id and id=new.room_id for update;
  if not found then return new; end if;
  if not exists(select 1 from public.hotel_housekeeping_tasks t
    where t.hotel_id=new.hotel_id and t.room_id=new.room_id
      and t.task_type='turnover' and t.status in ('open','assigned','in_progress','paused')) then
    insert into public.hotel_housekeeping_tasks(
      hotel_id,room_id,task_type,status,priority,title,notes,due_at,created_by
    ) values (
      new.hotel_id,new.room_id,'turnover','open','high','Guest checkout room turnover',
      'Automatically created after guest checkout. Room requires cleaning and supervisor inspection.',
      now()+interval '30 minutes',new.actor_user_id
    );
  end if;
  update public.hotel_rooms set operational_status='cleaning',housekeeping_status='dirty',updated_at=now()
   where hotel_id=new.hotel_id and id=new.room_id and operational_status<>'maintenance';
  return new;
end;
$turnover$;
drop trigger if exists hotel_checkout_create_turnover_task on public.hotel_room_operation_events;
create trigger hotel_checkout_create_turnover_task
after insert on public.hotel_room_operation_events
for each row when (new.event_type='checked_out')
execute function public.hotel_create_turnover_after_checkout();
revoke all on function public.hotel_create_turnover_after_checkout() from public,anon,authenticated;

create or replace view public.hotel_housekeeping_task_alerts
with (security_invoker=true)
as
select t.id,t.hotel_id,t.room_id,t.title,t.task_type,t.priority,t.status,
       t.assigned_staff_id,t.due_at,t.created_at,
       (t.due_at<now()) as is_overdue,
       greatest(0,extract(epoch from (now()-t.due_at))::bigint) as overdue_seconds
  from public.hotel_housekeeping_tasks t
 where t.status in ('open','assigned','in_progress','paused') and t.due_at is not null;
revoke all on public.hotel_housekeeping_task_alerts from anon,public;
grant select on public.hotel_housekeeping_task_alerts to authenticated;
create index if not exists hotel_housekeeping_due_alert_idx
  on public.hotel_housekeeping_tasks(hotel_id,due_at,status)
  where due_at is not null and status in ('open','assigned','in_progress','paused');
commit;
