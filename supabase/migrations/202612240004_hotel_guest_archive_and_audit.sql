-- PR2D: guest archive lifecycle and auditable reservation/room operations.
begin;

alter table public.hotel_guests
  add column if not exists archived_at timestamptz,
  add column if not exists archived_by uuid references auth.users(id) on delete set null;

create index if not exists hotel_guests_active_search_idx
  on public.hotel_guests(hotel_id,lower(full_name))
  where archived_at is null;

create or replace function public.hotel_audit_reservation_change()
returns trigger language plpgsql security definer set search_path=''
as $audit$
declare v_action text; v_details jsonb;
begin
 if tg_op='INSERT' then
  v_action:='created';
  v_details:=jsonb_build_object('status',new.status,'check_in_date',new.check_in_date,'check_out_date',new.check_out_date,'total_amount',new.total_amount);
 else
  v_action:='updated';
  v_details:=jsonb_build_object('old_status',old.status,'new_status',new.status,'old_check_in',old.check_in_date,'new_check_in',new.check_in_date,'old_check_out',old.check_out_date,'new_check_out',new.check_out_date,'total_amount',new.total_amount);
 end if;
 insert into public.hotel_audit_events(hotel_id,actor_user_id,action,entity_type,entity_id,details)
 values(new.hotel_id,(select auth.uid()),v_action,'reservation',new.id::text,v_details);
 return new;
end
$audit$;

drop trigger if exists hotel_reservation_audit on public.hotel_reservations;
create trigger hotel_reservation_audit
after insert or update on public.hotel_reservations
for each row execute function public.hotel_audit_reservation_change();

create or replace function public.hotel_audit_room_task_change()
returns trigger language plpgsql security definer set search_path=''
as $audit$
declare v_event text; v_from text;
begin
 if tg_op='INSERT' then v_from:=null; else v_from:=old.status; end if;
 if new.status is distinct from v_from then
  v_event:=case
   when tg_table_name='hotel_housekeeping_tasks' then 'housekeeping_changed'
   when new.status='completed' then 'maintenance_completed'
   else 'maintenance_started'
  end;
  insert into public.hotel_room_operation_events(hotel_id,room_id,event_type,from_status,to_status,notes,actor_user_id)
  values(new.hotel_id,new.room_id,v_event,v_from,new.status,
   case when tg_table_name='hotel_housekeeping_tasks' then new.title else new.title||': '||new.issue_description end,
   (select auth.uid()));
 end if;
 return new;
end
$audit$;

drop trigger if exists hotel_housekeeping_event_audit on public.hotel_housekeeping_tasks;
create trigger hotel_housekeeping_event_audit
after insert or update of status on public.hotel_housekeeping_tasks
for each row execute function public.hotel_audit_room_task_change();

drop trigger if exists hotel_maintenance_event_audit on public.hotel_maintenance_work_orders;
create trigger hotel_maintenance_event_audit
after insert or update of status on public.hotel_maintenance_work_orders
for each row execute function public.hotel_audit_room_task_change();

revoke all on function public.hotel_audit_reservation_change() from public,anon;
revoke all on function public.hotel_audit_room_task_change() from public,anon;


create or replace function public.hotel_audit_guest_change()
returns trigger language plpgsql security definer set search_path=''
as $audit$
declare v_action text;
begin
 if tg_op='INSERT' then v_action:='created';
 elsif old.archived_at is null and new.archived_at is not null then v_action:='archived';
 elsif old.archived_at is not null and new.archived_at is null then v_action:='restored';
 else v_action:='updated'; end if;
 insert into public.hotel_audit_events(hotel_id,actor_user_id,action,entity_type,entity_id,details)
 values(new.hotel_id,(select auth.uid()),v_action,'guest',new.id::text,jsonb_build_object('archived',new.archived_at is not null));
 return new;
end
$audit$;

drop trigger if exists hotel_guest_audit on public.hotel_guests;
create trigger hotel_guest_audit
after insert or update on public.hotel_guests
for each row execute function public.hotel_audit_guest_change();

revoke all on function public.hotel_audit_guest_change() from public,anon;


create or replace function public.hotel_audit_room_state_change()
returns trigger language plpgsql security definer set search_path=''
as $audit$
begin
 if old.operational_status is distinct from new.operational_status then
  insert into public.hotel_room_operation_events(hotel_id,room_id,event_type,from_status,to_status,notes,actor_user_id)
  values(new.hotel_id,new.id,'status_changed',old.operational_status,new.operational_status,'Room operational status updated',(select auth.uid()));
 end if;
 if old.housekeeping_status is distinct from new.housekeeping_status then
  insert into public.hotel_room_operation_events(hotel_id,room_id,event_type,from_status,to_status,notes,actor_user_id)
  values(new.hotel_id,new.id,'housekeeping_changed',old.housekeeping_status,new.housekeeping_status,'Room housekeeping status updated',(select auth.uid()));
 end if;
 return new;
end
$audit$;

drop trigger if exists hotel_room_state_audit on public.hotel_rooms;
create trigger hotel_room_state_audit
after update of operational_status,housekeeping_status on public.hotel_rooms
for each row execute function public.hotel_audit_room_state_change();

revoke all on function public.hotel_audit_room_state_change() from public,anon;

commit;
