-- PR6B: configurable housekeeping, staff workload, lost & found, supplies and schedules.
begin;

create table if not exists public.hotel_housekeeping_checklist_templates (
  id uuid primary key default gen_random_uuid(),
  hotel_id uuid not null references public.hotel_properties(id) on delete cascade,
  name text not null check (char_length(trim(name)) between 2 and 120),
  task_type text not null default 'cleaning'
    check (task_type in ('cleaning','turnover','inspection','deep_clean','linen','other')),
  items jsonb not null check (jsonb_typeof(items) = 'array' and jsonb_array_length(items) between 1 and 100),
  is_active boolean not null default true,
  created_by uuid references auth.users(id) on delete set null,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (hotel_id,id),
  unique (hotel_id,name)
);

alter table public.hotel_housekeeping_tasks
  add column if not exists checklist_template_id uuid;
do $constraint$
begin
  if not exists (
    select 1
      from pg_constraint
     where conname = 'hotel_housekeeping_task_template_fk'
       and conrelid = 'public.hotel_housekeeping_tasks'::regclass
  ) then
    alter table public.hotel_housekeeping_tasks
      add constraint hotel_housekeeping_task_template_fk
      foreign key (hotel_id,checklist_template_id)
      references public.hotel_housekeeping_checklist_templates(hotel_id,id)
      on delete set null (checklist_template_id);
  end if;
end;
$constraint$;

create table if not exists public.hotel_housekeeping_task_checklists (
  id uuid primary key default gen_random_uuid(),
  hotel_id uuid not null references public.hotel_properties(id) on delete cascade,
  task_id uuid not null,
  template_id uuid,
  checklist_snapshot jsonb not null
    check (jsonb_typeof(checklist_snapshot) = 'array' and jsonb_array_length(checklist_snapshot) between 1 and 100),
  results jsonb,
  completed_by uuid references auth.users(id) on delete set null,
  completed_at timestamptz,
  created_at timestamptz not null default now(),
  unique (hotel_id,task_id),
  foreign key (hotel_id,task_id) references public.hotel_housekeeping_tasks(hotel_id,id) on delete cascade,
  foreign key (hotel_id,template_id) references public.hotel_housekeeping_checklist_templates(hotel_id,id) on delete set null (template_id),
  check ((results is null and completed_at is null) or
         (jsonb_typeof(results) = 'array' and completed_at is not null))
);

create or replace function public.hotel_validate_housekeeping_checklist_template()
returns trigger language plpgsql set search_path=''
as $validate$
declare v_item jsonb; v_label text; v_seen text[]:=array[]::text[];
begin
  if jsonb_typeof(new.items)<>'array' or jsonb_array_length(new.items) not between 1 and 100 then
    raise exception 'Checklist templates require 1 to 100 items' using errcode='22023';
  end if;
  for v_item in select value from jsonb_array_elements(new.items) loop
    v_label:=nullif(trim(v_item->>'label'),'');
    if jsonb_typeof(v_item)<>'object' or v_label is null or char_length(v_label)>160 then
      raise exception 'Each checklist item requires a label up to 160 characters' using errcode='22023';
    end if;
    if v_label=any(v_seen) then
      raise exception 'Checklist item labels must be unique' using errcode='23505';
    end if;
    v_seen:=array_append(v_seen,v_label);
  end loop;
  return new;
end;
$validate$;
drop trigger if exists hotel_housekeeping_checklist_template_validate on public.hotel_housekeeping_checklist_templates;
create trigger hotel_housekeeping_checklist_template_validate
before insert or update of items on public.hotel_housekeeping_checklist_templates
for each row execute function public.hotel_validate_housekeeping_checklist_template();

create or replace function public.hotel_snapshot_housekeeping_checklist()
returns trigger language plpgsql security definer set search_path=''
as $snapshot$
declare v_items jsonb;
begin
  if new.checklist_template_id is null then return new; end if;
  select items into v_items from public.hotel_housekeeping_checklist_templates
   where hotel_id=new.hotel_id and id=new.checklist_template_id and is_active;
  if v_items is null then
    raise exception 'Active checklist template not found for this hotel' using errcode='23503';
  end if;
  insert into public.hotel_housekeeping_task_checklists(hotel_id,task_id,template_id,checklist_snapshot)
  values(new.hotel_id,new.id,new.checklist_template_id,v_items);
  return new;
end;
$snapshot$;

drop trigger if exists hotel_housekeeping_checklist_snapshot on public.hotel_housekeeping_tasks;
create trigger hotel_housekeeping_checklist_snapshot
after insert on public.hotel_housekeeping_tasks
for each row execute function public.hotel_snapshot_housekeeping_checklist();

create or replace function public.hotel_submit_housekeeping_checklist(
  p_task_id uuid, p_results jsonb
) returns public.hotel_housekeeping_task_checklists
language plpgsql security definer set search_path=''
as $checklist$
declare v_task public.hotel_housekeeping_tasks; v_checklist public.hotel_housekeeping_task_checklists;
        v_expected jsonb; v_item jsonb; v_count integer;
begin
  if auth.uid() is null then raise exception 'Authentication required' using errcode='28000'; end if;
  select * into v_task from public.hotel_housekeeping_tasks where id=p_task_id for update;
  if not found then raise exception 'Housekeeping task not found' using errcode='P0002'; end if;
  if not public.has_hotel_admin_access(v_task.hotel_id) then
    raise exception 'Hotel administrator access required' using errcode='42501';
  end if;
  select * into v_checklist from public.hotel_housekeeping_task_checklists
   where hotel_id=v_task.hotel_id and task_id=v_task.id for update;
  if not found then raise exception 'No checklist is attached to this task' using errcode='P0002'; end if;
  if v_task.status <> 'completed' then
    raise exception 'Complete the housekeeping task before submitting its checklist' using errcode='55000';
  end if;
  if v_checklist.completed_at is not null then
    raise exception 'Checklist results have already been submitted' using errcode='55000';
  end if;
  if p_results is null or jsonb_typeof(p_results)<>'array' then
    raise exception 'Checklist results must be an array' using errcode='22023';
  end if;
  select count(*) into v_count from jsonb_array_elements(v_checklist.checklist_snapshot);
  if jsonb_array_length(p_results) <> v_count then
    raise exception 'Every checklist item must have one result' using errcode='22023';
  end if;
  for v_item in select value from jsonb_array_elements(p_results) loop
    if jsonb_typeof(v_item)<>'object' or nullif(trim(v_item->>'label'),'') is null
       or coalesce(v_item->>'passed','') not in ('true','false') then
      raise exception 'Each result requires a label and boolean passed value' using errcode='22023';
    end if;
  end loop;
  if exists (
    select 1 from jsonb_array_elements(v_checklist.checklist_snapshot) src
    where (select count(*) from jsonb_array_elements(p_results) result
           where result->>'label'=src->>'label') <> 1
  ) then raise exception 'Results must match the saved checklist items exactly' using errcode='23514'; end if;
  update public.hotel_housekeeping_task_checklists
     set results=p_results,completed_by=auth.uid(),completed_at=now()
   where id=v_checklist.id returning * into v_checklist;
  return v_checklist;
end;
$checklist$;

create table if not exists public.hotel_lost_found_items (
  id uuid primary key default gen_random_uuid(),
  hotel_id uuid not null references public.hotel_properties(id) on delete cascade,
  item_name text not null check (char_length(trim(item_name)) between 2 and 160),
  description text,
  found_room_id uuid,
  found_location text,
  found_at timestamptz not null default now(),
  found_by uuid references auth.users(id) on delete set null,
  status text not null default 'found'
    check (status in ('found','stored','claimed','returned','disposed')),
  claimant_name text,
  claimant_contact text,
  claim_notes text,
  resolved_at timestamptz,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (hotel_id,id),
  foreign key (hotel_id,found_room_id) references public.hotel_rooms(hotel_id,id) on delete set null (found_room_id),
  check ((status in ('claimed','returned','disposed')) = (resolved_at is not null))
);

create table if not exists public.hotel_housekeeping_supplies (
  id uuid primary key default gen_random_uuid(),
  hotel_id uuid not null references public.hotel_properties(id) on delete cascade,
  item_code text not null,
  item_name text not null check (char_length(trim(item_name)) between 2 and 140),
  category text not null check (category in ('amenity','minibar')),
  unit_name text not null default 'piece',
  on_hand numeric(12,2) not null default 0 check (on_hand>=0),
  reorder_level numeric(12,2) not null default 0 check (reorder_level>=0),
  unit_cost numeric(12,2) not null default 0 check (unit_cost>=0),
  is_active boolean not null default true,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (hotel_id,id),
  unique (hotel_id,item_code)
);

create table if not exists public.hotel_housekeeping_supply_movements (
  id uuid primary key default gen_random_uuid(),
  hotel_id uuid not null references public.hotel_properties(id) on delete cascade,
  supply_id uuid not null,
  movement_type text not null check (movement_type in ('opening','purchase','issue','return','adjustment','write_off')),
  quantity numeric(12,2) not null check (quantity>0),
  reference_note text,
  actor_user_id uuid references auth.users(id) on delete set null,
  created_at timestamptz not null default now(),
  foreign key (hotel_id,supply_id) references public.hotel_housekeeping_supplies(hotel_id,id) on delete restrict
);

create or replace function public.hotel_apply_housekeeping_supply_movement()
returns trigger language plpgsql security definer set search_path=''
as $movement$
declare v_delta numeric(12,2);
begin
  v_delta := case when new.movement_type in ('opening','purchase','return') then new.quantity
                  when new.movement_type='adjustment' then new.quantity
                  else -new.quantity end;
  update public.hotel_housekeeping_supplies
     set on_hand=on_hand+v_delta,updated_at=now()
   where hotel_id=new.hotel_id and id=new.supply_id
     and on_hand+v_delta>=0;
  if not found then
    raise exception 'Supply item not found or movement would make stock negative' using errcode='23514';
  end if;
  return new;
end;
$movement$;
drop trigger if exists hotel_housekeeping_supply_movement_apply on public.hotel_housekeeping_supply_movements;
create trigger hotel_housekeeping_supply_movement_apply
before insert on public.hotel_housekeeping_supply_movements
for each row execute function public.hotel_apply_housekeeping_supply_movement();

create table if not exists public.hotel_housekeeping_schedules (
  id uuid primary key default gen_random_uuid(),
  hotel_id uuid not null references public.hotel_properties(id) on delete cascade,
  room_id uuid,
  task_type text not null default 'cleaning'
    check (task_type in ('cleaning','turnover','inspection','deep_clean','linen','other')),
  title text not null check (char_length(trim(title)) between 2 and 160),
  priority text not null default 'normal' check (priority in ('low','normal','high','urgent')),
  recurrence text not null check (recurrence in ('daily','weekly','monthly')),
  weekdays integer[] not null default '{}',
  assigned_staff_id uuid,
  next_run_at timestamptz not null,
  last_run_at timestamptz,
  is_active boolean not null default true,
  created_by uuid references auth.users(id) on delete set null,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (hotel_id,id),
  foreign key (hotel_id,room_id) references public.hotel_rooms(hotel_id,id) on delete cascade,
  foreign key (hotel_id,assigned_staff_id) references public.hotel_staff_profiles(hotel_id,id) on delete set null (assigned_staff_id),
  check (array_position(weekdays,0) is null and array_position(weekdays,8) is null)
);

create or replace function public.hotel_generate_housekeeping_scheduled_tasks(
  p_hotel_id uuid, p_through timestamptz default now()
) returns integer
language plpgsql security invoker set search_path=''
as $schedule$
declare v_schedule public.hotel_housekeeping_schedules; v_created integer:=0; v_iterations integer; v_rows integer;
begin
  if auth.uid() is null then raise exception 'Authentication required' using errcode='28000'; end if;
  if not public.has_hotel_admin_access(p_hotel_id) then
    raise exception 'Hotel administrator access required' using errcode='42501';
  end if;
  for v_schedule in
    select * from public.hotel_housekeeping_schedules
     where hotel_id=p_hotel_id and is_active and next_run_at<=p_through
     order by next_run_at for update
  loop
    v_iterations:=0;
    while v_schedule.next_run_at<=p_through and v_iterations<100 loop
      if v_schedule.recurrence<>'weekly' or
         extract(isodow from v_schedule.next_run_at)::integer=any(v_schedule.weekdays) then
        insert into public.hotel_housekeeping_tasks
          (hotel_id,room_id,task_type,status,priority,title,assigned_staff_id,due_at,created_by)
        select p_hotel_id,v_schedule.room_id,v_schedule.task_type,'open',v_schedule.priority,
               v_schedule.title,v_schedule.assigned_staff_id,v_schedule.next_run_at,auth.uid()
        where v_schedule.room_id is not null;
        if v_schedule.room_id is not null then v_created:=v_created+1; end if;
      end if;
      v_schedule.next_run_at:=case v_schedule.recurrence
        when 'daily' then v_schedule.next_run_at+interval '1 day'
        when 'weekly' then v_schedule.next_run_at+case when cardinality(v_schedule.weekdays)=0 then interval '7 days' else interval '1 day' end
        else (v_schedule.next_run_at+interval '1 month') end;
      v_iterations:=v_iterations+1;
      exit when v_schedule.recurrence='monthly';
    end loop;
    update public.hotel_housekeeping_schedules
       set next_run_at=v_schedule.next_run_at,last_run_at=p_through,updated_at=now()
     where id=v_schedule.id and hotel_id=p_hotel_id;
  end loop;
  return v_created;
end;
$schedule$;

create index if not exists hotel_housekeeping_checklist_templates_active_idx
  on public.hotel_housekeeping_checklist_templates(hotel_id,is_active,task_type);
create index if not exists hotel_lost_found_status_idx
  on public.hotel_lost_found_items(hotel_id,status,found_at desc);
create index if not exists hotel_housekeeping_supplies_low_stock_idx
  on public.hotel_housekeeping_supplies(hotel_id,is_active,category,on_hand,reorder_level);
create index if not exists hotel_housekeeping_schedule_due_idx
  on public.hotel_housekeeping_schedules(hotel_id,is_active,next_run_at);
create index if not exists hotel_housekeeping_supply_movement_history_idx
  on public.hotel_housekeeping_supply_movements(hotel_id,supply_id,created_at desc);

do $policies$
declare t text;
begin
  foreach t in array array[
    'hotel_housekeeping_checklist_templates','hotel_housekeeping_task_checklists',
    'hotel_lost_found_items','hotel_housekeeping_supplies',
    'hotel_housekeeping_supply_movements','hotel_housekeeping_schedules'
  ] loop
    execute format('alter table public.%I enable row level security',t);
    execute format('revoke all on public.%I from anon,public',t);
    execute format('grant select,insert,update,delete on public.%I to authenticated',t);
    execute format('drop policy if exists %I on public.%I',t||'_member_read',t);
    execute format('create policy %I on public.%I for select to authenticated using (public.is_hotel_member(hotel_id))',t||'_member_read',t);
    execute format('drop policy if exists %I on public.%I',t||'_admin_manage',t);
    execute format('create policy %I on public.%I for all to authenticated using (public.has_hotel_admin_access(hotel_id)) with check (public.has_hotel_admin_access(hotel_id))',t||'_admin_manage',t);
  end loop;
end;
$policies$;

-- Checklist snapshots are readable but can only be completed once through the guarded RPC.
drop policy if exists hotel_housekeeping_task_checklists_admin_manage
  on public.hotel_housekeeping_task_checklists;
revoke insert,update,delete on public.hotel_housekeeping_task_checklists from authenticated;
grant select on public.hotel_housekeeping_task_checklists to authenticated;

-- Supply movements are append-only; stock changes occur through the movement trigger.
drop policy if exists hotel_housekeeping_supply_movements_admin_manage
  on public.hotel_housekeeping_supply_movements;
revoke update,delete on public.hotel_housekeeping_supply_movements from authenticated;
drop policy if exists hotel_housekeeping_supply_movements_admin_insert
  on public.hotel_housekeeping_supply_movements;
create policy hotel_housekeeping_supply_movements_admin_insert
  on public.hotel_housekeeping_supply_movements for insert to authenticated
  with check (public.has_hotel_admin_access(hotel_id));


create or replace view public.hotel_housekeeping_staff_workload
with (security_invoker=true) as
select hotel_id,assigned_staff_id,
       count(*) filter (where status in ('open','assigned','in_progress')) as active_tasks,
       count(*) filter (where status in ('open','assigned','in_progress') and due_at<now()) as overdue_tasks,
       count(*) filter (where status='completed' and completed_at::date=current_date) as completed_today
from public.hotel_housekeeping_tasks
group by hotel_id,assigned_staff_id;

create or replace view public.hotel_housekeeping_alerts
with (security_invoker=true) as
select hotel_id,'overdue_task'::text as alert_type,id as reference_id,
       'Housekeeping task overdue: '||title as message,due_at as occurred_at
from public.hotel_housekeeping_tasks
where status in ('open','assigned','in_progress') and due_at<now()
union all
select hotel_id,'low_supply'::text,id,
       'Low stock: '||item_name||' ('||on_hand::text||' '||unit_name||')',
       updated_at
from public.hotel_housekeeping_supplies
where is_active and on_hand<=reorder_level;

revoke all on function public.hotel_validate_housekeeping_checklist_template() from public,anon;
revoke all on function public.hotel_snapshot_housekeeping_checklist() from public,anon;
revoke all on function public.hotel_apply_housekeeping_supply_movement() from public,anon;
revoke all on function public.hotel_submit_housekeeping_checklist(uuid,jsonb) from public,anon;
grant execute on function public.hotel_submit_housekeeping_checklist(uuid,jsonb) to authenticated;
revoke all on function public.hotel_generate_housekeeping_scheduled_tasks(uuid,timestamptz) from public,anon;
grant execute on function public.hotel_generate_housekeeping_scheduled_tasks(uuid,timestamptz) to authenticated;
grant select on public.hotel_housekeeping_staff_workload,public.hotel_housekeeping_alerts to authenticated;

commit;
