-- PR6A: auditable housekeeping inspection and room-readiness approval.
begin;

create table if not exists public.hotel_housekeeping_inspections (
  id uuid primary key default gen_random_uuid(),
  hotel_id uuid not null references public.hotel_properties(id) on delete cascade,
  task_id uuid not null,
  room_id uuid not null,
  result text not null check (result in ('passed','failed')),
  checklist jsonb not null default '[]'::jsonb
    check (jsonb_typeof(checklist) = 'array' and jsonb_array_length(checklist) between 1 and 100),
  notes text check (notes is null or char_length(notes) <= 2000),
  inspected_by uuid not null references auth.users(id) on delete restrict,
  inspected_at timestamptz not null default now(),
  unique (hotel_id, id),
  foreign key (hotel_id, task_id)
    references public.hotel_housekeeping_tasks(hotel_id, id) on delete restrict,
  foreign key (hotel_id, room_id)
    references public.hotel_rooms(hotel_id, id) on delete restrict
);

alter table public.hotel_room_operation_events
  drop constraint if exists hotel_room_operation_events_event_type_check;
alter table public.hotel_room_operation_events
  add constraint hotel_room_operation_events_event_type_check
  check (event_type in ('status_changed','housekeeping_changed','room_allocated',
    'room_released','checked_in','checked_out','maintenance_started',
    'maintenance_completed','housekeeping_inspection'));

create index if not exists hotel_housekeeping_inspections_room_history_idx
  on public.hotel_housekeeping_inspections(hotel_id, room_id, inspected_at desc);
create index if not exists hotel_housekeeping_inspections_task_history_idx
  on public.hotel_housekeeping_inspections(hotel_id, task_id, inspected_at desc);

alter table public.hotel_housekeeping_inspections enable row level security;
revoke all on public.hotel_housekeeping_inspections from anon, public;
grant select, insert on public.hotel_housekeeping_inspections to authenticated;
drop policy if exists hotel_housekeeping_inspections_member_read
  on public.hotel_housekeeping_inspections;
create policy hotel_housekeeping_inspections_member_read
  on public.hotel_housekeeping_inspections
  for select to authenticated
  using (public.is_hotel_member(hotel_id));
drop policy if exists hotel_housekeeping_inspections_admin_insert
  on public.hotel_housekeeping_inspections;
create policy hotel_housekeeping_inspections_admin_insert
  on public.hotel_housekeeping_inspections
  for insert to authenticated
  with check (public.has_hotel_admin_access(hotel_id));

create or replace function public.hotel_submit_housekeeping_inspection(
  p_task_id uuid,
  p_result text,
  p_checklist jsonb,
  p_notes text default null
) returns public.hotel_housekeeping_inspections
language plpgsql
security invoker
set search_path = ''
as $inspection$
declare
  v_task public.hotel_housekeeping_tasks;
  v_inspection public.hotel_housekeeping_inspections;
  v_item jsonb;
begin
  if auth.uid() is null then
    raise exception 'Authentication required' using errcode = '28000';
  end if;
  if p_result not in ('passed','failed') then
    raise exception 'Inspection result must be passed or failed' using errcode = '22023';
  end if;
  if p_checklist is null or jsonb_typeof(p_checklist) <> 'array'
     or jsonb_array_length(p_checklist) not between 1 and 100 then
    raise exception 'Provide between 1 and 100 checklist results' using errcode = '22023';
  end if;
  if p_notes is not null and char_length(p_notes) > 2000 then
    raise exception 'Inspection notes cannot exceed 2000 characters' using errcode = '22023';
  end if;
  for v_item in select value from jsonb_array_elements(p_checklist)
  loop
    if jsonb_typeof(v_item) <> 'object'
       or nullif(trim(v_item->>'label'),'') is null
       or char_length(v_item->>'label') > 160
       or coalesce(v_item->>'passed','') not in ('true','false') then
      raise exception 'Each checklist item requires a label and boolean passed value'
        using errcode = '22023';
    end if;
  end loop;

  select * into v_task
    from public.hotel_housekeeping_tasks
   where id = p_task_id
   for update;
  if not found then
    raise exception 'Housekeeping task not found' using errcode = 'P0002';
  end if;
  if not public.has_hotel_admin_access(v_task.hotel_id) then
    raise exception 'Hotel administrator access required' using errcode = '42501';
  end if;
  if v_task.task_type not in ('cleaning','turnover','deep_clean') then
    raise exception 'Only completed cleaning tasks can be inspected' using errcode = '22023';
  end if;
  if v_task.status <> 'completed' then
    raise exception 'Complete the cleaning task before inspection' using errcode = '55000';
  end if;
  if p_result = 'passed' and exists (
    select 1 from jsonb_array_elements(p_checklist) as item(value)
     where coalesce(value->>'passed','false') <> 'true'
  ) then
    raise exception 'A failed checklist item cannot receive a passing inspection'
      using errcode = '23514';
  end if;

  insert into public.hotel_housekeeping_inspections
    (hotel_id, task_id, room_id, result, checklist, notes, inspected_by)
  values
    (v_task.hotel_id, v_task.id, v_task.room_id, p_result, p_checklist,
     nullif(trim(p_notes),''), auth.uid())
  returning * into v_inspection;

  update public.hotel_rooms
     set housekeeping_status = case when p_result = 'passed' then 'inspected' else 'dirty' end,
         operational_status = case
           when p_result = 'failed' and operational_status in ('available','cleaning') then 'cleaning'
           when p_result = 'passed' and operational_status = 'cleaning' then 'available'
           else operational_status
         end,
         updated_at = now()
   where hotel_id = v_task.hotel_id and id = v_task.room_id;

  insert into public.hotel_room_operation_events
    (hotel_id, room_id, event_type, from_status, to_status, notes, actor_user_id)
  values
    (v_task.hotel_id, v_task.room_id, 'housekeeping_inspection',
     case when p_result = 'passed' then 'pending_inspection' else 'inspection_failed' end,
     p_result, coalesce(nullif(trim(p_notes),''), 'Housekeeping inspection ' || p_result),
     auth.uid());

  return v_inspection;
end;
$inspection$;

revoke all on function public.hotel_submit_housekeeping_inspection(uuid,text,jsonb,text)
  from public, anon;
grant execute on function public.hotel_submit_housekeeping_inspection(uuid,text,jsonb,text)
  to authenticated;

comment on table public.hotel_housekeeping_inspections is
  'Append-only record of room cleaning inspections and checklist outcomes.';
comment on function public.hotel_submit_housekeeping_inspection(uuid,text,jsonb,text) is
  'Validates inspection checklist and updates room readiness atomically; hotel-admin only.';

commit;
