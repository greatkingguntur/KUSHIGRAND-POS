-- PR2: enforce inspection-gated room readiness and complete task lifecycle.
begin;
alter table public.hotel_housekeeping_tasks drop constraint if exists hotel_housekeeping_tasks_status_check;
alter table public.hotel_housekeeping_tasks add constraint hotel_housekeeping_tasks_status_check
 check (status in ('open','assigned','in_progress','paused','completed','cancelled'));
create or replace function public.hotel_sync_room_from_housekeeping()
returns trigger language plpgsql security definer set search_path=''
as $$
begin
 if new.status='in_progress' then
  update public.hotel_rooms set housekeeping_status='in_progress',operational_status=case when operational_status='available' then 'cleaning' else operational_status end,updated_at=now() where hotel_id=new.hotel_id and id=new.room_id;
 elsif new.status='completed' and new.task_type in ('cleaning','turnover','deep_clean') then
  update public.hotel_rooms set housekeeping_status='clean',operational_status=case when operational_status='available' then 'cleaning' else operational_status end,updated_at=now() where hotel_id=new.hotel_id and id=new.room_id;
 elsif new.status='completed' and new.task_type='inspection' then
  update public.hotel_rooms set housekeeping_status='inspected',updated_at=now() where hotel_id=new.hotel_id and id=new.room_id;
 end if;
 if new.status='completed' and old.status is distinct from new.status then new.completed_at:=now(); elsif new.status<>'completed' then new.completed_at:=null; end if;
 new.updated_at:=now(); return new;
end $$;
create or replace function public.hotel_submit_housekeeping_inspection(p_task_id uuid,p_result text,p_checklist jsonb,p_notes text default null)
returns public.hotel_housekeeping_inspections language plpgsql security invoker set search_path=''
as $inspection$
declare v_task public.hotel_housekeeping_tasks; v_inspection public.hotel_housekeeping_inspections; v_item jsonb;
begin
 if auth.uid() is null then raise exception 'Authentication required' using errcode='28000'; end if;
 if p_result not in ('passed','failed') then raise exception 'Inspection result must be passed or failed' using errcode='22023'; end if;
 if p_checklist is null or jsonb_typeof(p_checklist)<>'array' or jsonb_array_length(p_checklist) not between 1 and 100 then raise exception 'Provide between 1 and 100 checklist results' using errcode='22023'; end if;
 if p_notes is not null and char_length(p_notes)>2000 then raise exception 'Inspection notes too long' using errcode='22023'; end if;
 for v_item in select value from jsonb_array_elements(p_checklist) loop
  if jsonb_typeof(v_item)<>'object' or nullif(trim(v_item->>'label'),'') is null or char_length(v_item->>'label')>160 or coalesce(v_item->>'passed','') not in ('true','false') then raise exception 'Each checklist item requires a label and boolean passed value' using errcode='22023'; end if;
 end loop;
 select * into v_task from public.hotel_housekeeping_tasks where id=p_task_id for update;
 if not found then raise exception 'Housekeeping task not found' using errcode='P0002'; end if;
 if not public.has_hotel_admin_access(v_task.hotel_id) then raise exception 'Hotel administrator access required' using errcode='42501'; end if;
 if v_task.task_type not in ('cleaning','turnover','deep_clean') or v_task.status<>'completed' then raise exception 'Complete a cleaning task before inspection' using errcode='55000'; end if;
 if p_result='passed' and exists(select 1 from jsonb_array_elements(p_checklist) x where coalesce(x->>'passed','false')<>'true') then raise exception 'Failed checklist items cannot pass inspection' using errcode='23514'; end if;
 insert into public.hotel_housekeeping_inspections(hotel_id,task_id,room_id,result,checklist,notes,inspected_by)
 values(v_task.hotel_id,v_task.id,v_task.room_id,p_result,p_checklist,nullif(trim(p_notes),''),auth.uid()) returning * into v_inspection;
 update public.hotel_rooms set housekeeping_status=case when p_result='passed' then 'inspected' else 'dirty' end,
 operational_status=case when p_result='failed' and operational_status in ('available','cleaning') then 'cleaning'
 when p_result='passed' and operational_status='cleaning' and not exists(select 1 from public.hotel_maintenance_work_orders m where m.hotel_id=v_task.hotel_id and m.room_id=v_task.room_id and m.status in ('open','in_progress')) then 'available' else operational_status end,
 updated_at=now() where hotel_id=v_task.hotel_id and id=v_task.room_id;
 insert into public.hotel_room_operation_events(hotel_id,room_id,event_type,from_status,to_status,notes,actor_user_id)
 values(v_task.hotel_id,v_task.room_id,'housekeeping_inspection',case when p_result='passed' then 'cleaning' else 'clean' end,case when p_result='passed' then 'inspected' else 'dirty' end,nullif(trim(p_notes),''),auth.uid());
 return v_inspection;
end;
$inspection$;
revoke all on function public.hotel_sync_room_from_housekeeping() from public,anon;
revoke all on function public.hotel_submit_housekeeping_inspection(uuid,text,jsonb,text) from public,anon;
grant execute on function public.hotel_submit_housekeeping_inspection(uuid,text,jsonb,text) to authenticated;
commit;
