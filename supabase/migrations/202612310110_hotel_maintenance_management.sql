-- PR6C: maintenance intake, assets, technician assignments and preventive maintenance.
begin;

create table if not exists public.hotel_maintenance_assets (
  id uuid primary key default gen_random_uuid(),
  hotel_id uuid not null references public.hotel_properties(id) on delete cascade,
  room_id uuid,
  asset_code text not null,
  asset_name text not null check (char_length(trim(asset_name)) between 2 and 160),
  category text not null check (category in ('hvac','electrical','plumbing','lift','fire_safety','appliance','it','furniture','other')),
  manufacturer text,
  model_number text,
  serial_number text,
  location_description text,
  purchased_on date,
  warranty_expires_on date,
  commissioned_on date,
  asset_status text not null default 'operational' check (asset_status in ('operational','under_maintenance','out_of_service','retired')),
  notes text,
  created_by uuid references auth.users(id) on delete set null,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (hotel_id,id),
  unique (hotel_id,asset_code),
  foreign key (hotel_id,room_id) references public.hotel_rooms(hotel_id,id) on delete set null (room_id),
  check (warranty_expires_on is null or purchased_on is null or warranty_expires_on>=purchased_on)
);

alter table public.hotel_maintenance_work_orders alter column room_id drop not null;

alter table public.hotel_maintenance_work_orders
  add column if not exists category text not null default 'other'
    check (category in ('hvac','electrical','plumbing','lift','fire_safety','appliance','it','furniture','other')),
  add column if not exists asset_id uuid,
  add column if not exists due_at timestamptz,
  add column if not exists scheduled_for timestamptz,
  add column if not exists source text not null default 'manual'
    check (source in ('manual','request','preventive')),
  add column if not exists closed_by uuid references auth.users(id) on delete set null,
  add column if not exists resolution_code text
    check (resolution_code is null or resolution_code in ('repaired','replaced','adjusted','no_fault_found','deferred','other'));

do $constraint$
begin
  if not exists (
    select 1 from pg_constraint
     where conname = 'hotel_maintenance_work_order_asset_fk'
       and conrelid = 'public.hotel_maintenance_work_orders'::regclass
  ) then
    alter table public.hotel_maintenance_work_orders
      add constraint hotel_maintenance_work_order_asset_fk
      foreign key (hotel_id,asset_id) references public.hotel_maintenance_assets(hotel_id,id)
      on delete set null (asset_id);
  end if;
end;
$constraint$;

create table if not exists public.hotel_maintenance_requests (
  id uuid primary key default gen_random_uuid(),
  hotel_id uuid not null references public.hotel_properties(id) on delete cascade,
  room_id uuid,
  asset_id uuid,
  request_number text not null,
  title text not null check (char_length(trim(title)) between 2 and 160),
  description text not null check (char_length(trim(description)) between 5 and 4000),
  category text not null default 'other'
    check (category in ('hvac','electrical','plumbing','lift','fire_safety','appliance','it','furniture','other')),
  priority text not null default 'normal' check (priority in ('low','normal','high','urgent')),
  status text not null default 'submitted'
    check (status in ('submitted','acknowledged','converted','rejected','cancelled')),
  reported_by uuid references auth.users(id) on delete set null,
  reported_at timestamptz not null default now(),
  acknowledged_by uuid references auth.users(id) on delete set null,
  acknowledged_at timestamptz,
  work_order_id uuid,
  rejection_reason text,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (hotel_id,id),
  unique (hotel_id,request_number),
  foreign key (hotel_id,room_id) references public.hotel_rooms(hotel_id,id) on delete set null (room_id),
  foreign key (hotel_id,asset_id) references public.hotel_maintenance_assets(hotel_id,id) on delete set null (asset_id)
);

do $constraint$
begin
  if not exists (
    select 1 from pg_constraint
     where conname = 'hotel_maintenance_request_work_order_fk'
       and conrelid = 'public.hotel_maintenance_requests'::regclass
  ) then
    alter table public.hotel_maintenance_requests
      add constraint hotel_maintenance_request_work_order_fk
      foreign key (hotel_id,work_order_id) references public.hotel_maintenance_work_orders(hotel_id,id)
      on delete set null (work_order_id);
  end if;
end;
$constraint$;

create table if not exists public.hotel_maintenance_technician_assignments (
  id uuid primary key default gen_random_uuid(),
  hotel_id uuid not null references public.hotel_properties(id) on delete cascade,
  work_order_id uuid not null,
  staff_id uuid not null,
  assignment_role text not null default 'technician'
    check (assignment_role in ('lead','technician','helper','supervisor')),
  assigned_by uuid references auth.users(id) on delete set null,
  assigned_at timestamptz not null default now(),
  unassigned_at timestamptz,
  notes text,
  unique (hotel_id,id),
  foreign key (hotel_id,work_order_id) references public.hotel_maintenance_work_orders(hotel_id,id) on delete cascade,
  foreign key (hotel_id,staff_id) references public.hotel_staff_profiles(hotel_id,id) on delete restrict
);

create unique index if not exists hotel_maintenance_one_active_assignment_idx
  on public.hotel_maintenance_technician_assignments(hotel_id,work_order_id,staff_id)
  where unassigned_at is null;

create table if not exists public.hotel_maintenance_work_order_events (
  id uuid primary key default gen_random_uuid(),
  hotel_id uuid not null references public.hotel_properties(id) on delete cascade,
  work_order_id uuid not null,
  event_type text not null check (event_type in ('created','assigned','status_changed','note_added','cost_updated','completed','cancelled')),
  from_status text,
  to_status text,
  event_note text,
  actor_user_id uuid references auth.users(id) on delete set null,
  created_at timestamptz not null default now(),
  foreign key (hotel_id,work_order_id) references public.hotel_maintenance_work_orders(hotel_id,id) on delete cascade
);

create table if not exists public.hotel_preventive_maintenance_schedules (
  id uuid primary key default gen_random_uuid(),
  hotel_id uuid not null references public.hotel_properties(id) on delete cascade,
  asset_id uuid not null,
  room_id uuid,
  title text not null check (char_length(trim(title)) between 2 and 160),
  instructions text,
  category text not null default 'other'
    check (category in ('hvac','electrical','plumbing','lift','fire_safety','appliance','it','furniture','other')),
  priority text not null default 'normal' check (priority in ('low','normal','high','urgent')),
  recurrence text not null check (recurrence in ('daily','weekly','monthly','quarterly','yearly')),
  interval_count integer not null default 1 check (interval_count between 1 and 24),
  next_due_at timestamptz not null,
  last_generated_at timestamptz,
  assigned_staff_id uuid,
  estimated_cost numeric(12,2) not null default 0 check (estimated_cost>=0),
  is_active boolean not null default true,
  created_by uuid references auth.users(id) on delete set null,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (hotel_id,id),
  foreign key (hotel_id,asset_id) references public.hotel_maintenance_assets(hotel_id,id) on delete cascade,
  foreign key (hotel_id,room_id) references public.hotel_rooms(hotel_id,id) on delete set null (room_id),
  foreign key (hotel_id,assigned_staff_id) references public.hotel_staff_profiles(hotel_id,id) on delete set null (assigned_staff_id)
);

create index if not exists hotel_maintenance_requests_queue_idx
  on public.hotel_maintenance_requests(hotel_id,status,priority,reported_at desc);
create index if not exists hotel_maintenance_assets_room_idx
  on public.hotel_maintenance_assets(hotel_id,room_id,asset_status);
create index if not exists hotel_maintenance_work_orders_due_idx
  on public.hotel_maintenance_work_orders(hotel_id,status,due_at,priority);
create index if not exists hotel_preventive_maintenance_due_idx
  on public.hotel_preventive_maintenance_schedules(hotel_id,is_active,next_due_at);

-- All maintenance records are tenant scoped. Members may report issues and read queues;
-- hotel admins manage assets, schedules, assignments and work orders.
do $policies$
declare t text;
begin
  foreach t in array array[
    'hotel_maintenance_assets','hotel_maintenance_requests',
    'hotel_maintenance_technician_assignments','hotel_maintenance_work_order_events',
    'hotel_preventive_maintenance_schedules'
  ] loop
    execute format('alter table public.%I enable row level security',t);
    execute format('revoke all on public.%I from anon,public',t);
    execute format('grant select on public.%I to authenticated',t);
    execute format('drop policy if exists %I on public.%I',t||'_member_read',t);
    execute format('create policy %I on public.%I for select to authenticated using (public.is_hotel_member(hotel_id))',t||'_member_read',t);
    execute format('drop policy if exists %I on public.%I',t||'_admin_manage',t);
    execute format('create policy %I on public.%I for all to authenticated using (public.has_hotel_admin_access(hotel_id)) with check (public.has_hotel_admin_access(hotel_id))',t||'_admin_manage',t);
  end loop;
end;
$policies$;

grant insert on public.hotel_maintenance_requests to authenticated;
drop policy if exists hotel_maintenance_requests_member_report on public.hotel_maintenance_requests;
create policy hotel_maintenance_requests_member_report
  on public.hotel_maintenance_requests for insert to authenticated
  with check (public.is_hotel_member(hotel_id) and reported_by=(select auth.uid()));

grant select,insert,update,delete on public.hotel_maintenance_assets,public.hotel_maintenance_technician_assignments,public.hotel_preventive_maintenance_schedules to authenticated;

-- Event history is immutable to client roles.
revoke insert,update,delete on public.hotel_maintenance_work_order_events from authenticated;
grant select on public.hotel_maintenance_work_order_events to authenticated;

create or replace function public.hotel_record_maintenance_work_order_creation()
returns trigger language plpgsql security definer set search_path=''
as $record$
begin
  insert into public.hotel_maintenance_work_order_events(hotel_id,work_order_id,event_type,to_status,event_note,actor_user_id)
  values(new.hotel_id,new.id,'created',new.status,'Work order created ('||new.source||')',new.created_by);
  if new.asset_id is not null then
    update public.hotel_maintenance_assets set asset_status='under_maintenance',updated_at=now()
     where hotel_id=new.hotel_id and id=new.asset_id and asset_status<>'retired';
  end if;
  return new;
end;
$record$;
drop trigger if exists hotel_maintenance_work_order_created on public.hotel_maintenance_work_orders;
create trigger hotel_maintenance_work_order_created
after insert on public.hotel_maintenance_work_orders
for each row execute function public.hotel_record_maintenance_work_order_creation();
revoke all on function public.hotel_record_maintenance_work_order_creation() from public,anon;

create or replace function public.hotel_report_maintenance_issue(
  p_hotel_id uuid,p_room_id uuid,p_asset_id uuid,p_title text,p_description text,
  p_category text default 'other',p_priority text default 'normal'
) returns public.hotel_maintenance_requests
language plpgsql security definer set search_path=''
as $report$
declare v_request public.hotel_maintenance_requests; v_number text;
begin
  if auth.uid() is null or not public.is_hotel_member(p_hotel_id) then
    raise exception 'Active hotel membership required' using errcode='42501';
  end if;
  if nullif(trim(p_title),'') is null or char_length(trim(p_title))>160
     or nullif(trim(p_description),'') is null or char_length(trim(p_description))<5
     or char_length(trim(p_description))>4000 then
    raise exception 'A title and description of 5 to 4000 characters are required' using errcode='22023';
  end if;
  if p_category not in ('hvac','electrical','plumbing','lift','fire_safety','appliance','it','furniture','other')
     or p_priority not in ('low','normal','high','urgent') then
    raise exception 'Invalid category or priority' using errcode='22023';
  end if;
  if p_room_id is not null and not exists(select 1 from public.hotel_rooms where hotel_id=p_hotel_id and id=p_room_id) then
    raise exception 'Room does not belong to this hotel' using errcode='23503';
  end if;
  if p_asset_id is not null and not exists(select 1 from public.hotel_maintenance_assets where hotel_id=p_hotel_id and id=p_asset_id) then
    raise exception 'Asset does not belong to this hotel' using errcode='23503';
  end if;
  v_number:='MR-'||to_char(now(),'YYMMDD')||'-'||upper(substr(replace(gen_random_uuid()::text,'-',''),1,8));
  insert into public.hotel_maintenance_requests(hotel_id,room_id,asset_id,request_number,title,description,category,priority,reported_by)
  values(p_hotel_id,p_room_id,p_asset_id,v_number,trim(p_title),trim(p_description),p_category,p_priority,auth.uid())
  returning * into v_request;
  return v_request;
end;
$report$;

create or replace function public.hotel_convert_maintenance_request(
  p_request_id uuid,p_assigned_staff_id uuid default null,p_due_at timestamptz default null,
  p_estimated_cost numeric default 0
) returns public.hotel_maintenance_work_orders
language plpgsql security definer set search_path=''
as $convert$
declare v_request public.hotel_maintenance_requests; v_order public.hotel_maintenance_work_orders;
        v_number text;
begin
  if auth.uid() is null then raise exception 'Authentication required' using errcode='28000'; end if;
  select * into v_request from public.hotel_maintenance_requests where id=p_request_id for update;
  if not found then raise exception 'Maintenance request not found' using errcode='P0002'; end if;
  if not public.has_hotel_admin_access(v_request.hotel_id) then
    raise exception 'Hotel administrator access required' using errcode='42501';
  end if;
  if v_request.status not in ('submitted','acknowledged') then
    raise exception 'Only pending requests can be converted' using errcode='55000';
  end if;
  if p_assigned_staff_id is not null and not exists(select 1 from public.hotel_staff_profiles where hotel_id=v_request.hotel_id and id=p_assigned_staff_id and employment_status='active') then
    raise exception 'Technician must be active staff at this hotel' using errcode='23503';
  end if;
  if coalesce(p_estimated_cost,0)<0 then raise exception 'Estimated cost cannot be negative' using errcode='22023'; end if;
  v_number:='WO-'||to_char(now(),'YYMMDD')||'-'||upper(substr(replace(gen_random_uuid()::text,'-',''),1,8));
  insert into public.hotel_maintenance_work_orders(
    hotel_id,room_id,work_order_number,title,issue_description,status,priority,
    assigned_staff_id,estimated_cost,created_by,category,asset_id,due_at,source
  ) values (
    v_request.hotel_id,coalesce(v_request.room_id,(select room_id from public.hotel_maintenance_assets where hotel_id=v_request.hotel_id and id=v_request.asset_id)),
    v_number,v_request.title,v_request.description,'open',v_request.priority,
    p_assigned_staff_id,coalesce(p_estimated_cost,0),auth.uid(),v_request.category,v_request.asset_id,p_due_at,'request'
  ) returning * into v_order;
  update public.hotel_maintenance_requests set status='converted',acknowledged_by=auth.uid(),
    acknowledged_at=now(),work_order_id=v_order.id,updated_at=now() where id=v_request.id;
  if p_assigned_staff_id is not null then
    insert into public.hotel_maintenance_technician_assignments(hotel_id,work_order_id,staff_id,assignment_role,assigned_by)
    values(v_order.hotel_id,v_order.id,p_assigned_staff_id,'lead',auth.uid());
  end if;
  return v_order;
end;
$convert$;

create or replace function public.hotel_assign_maintenance_technician(
  p_work_order_id uuid,p_staff_id uuid,p_assignment_role text default 'technician'
) returns public.hotel_maintenance_technician_assignments
language plpgsql security definer set search_path=''
as $assign$
declare v_order public.hotel_maintenance_work_orders; v_assignment public.hotel_maintenance_technician_assignments;
begin
  if auth.uid() is null then raise exception 'Authentication required' using errcode='28000'; end if;
  select * into v_order from public.hotel_maintenance_work_orders where id=p_work_order_id for update;
  if not found then raise exception 'Work order not found' using errcode='P0002'; end if;
  if not public.has_hotel_admin_access(v_order.hotel_id) then
    raise exception 'Hotel administrator access required' using errcode='42501';
  end if;
  if v_order.status not in ('open','in_progress') then
    raise exception 'Only active work orders can be assigned' using errcode='55000';
  end if;
  if p_assignment_role not in ('lead','technician','helper','supervisor') then
    raise exception 'Invalid assignment role' using errcode='22023';
  end if;
  if not exists(select 1 from public.hotel_staff_profiles where hotel_id=v_order.hotel_id and id=p_staff_id and employment_status='active') then
    raise exception 'Technician must be active staff at this hotel' using errcode='23503';
  end if;
  insert into public.hotel_maintenance_technician_assignments(hotel_id,work_order_id,staff_id,assignment_role,assigned_by)
  values(v_order.hotel_id,v_order.id,p_staff_id,p_assignment_role,auth.uid())
  on conflict (hotel_id,work_order_id,staff_id) where unassigned_at is null
  do update set assignment_role=excluded.assignment_role,assigned_by=excluded.assigned_by,assigned_at=now()
  returning * into v_assignment;
  update public.hotel_maintenance_work_orders set assigned_staff_id=p_staff_id,updated_at=now()
   where hotel_id=v_order.hotel_id and id=v_order.id;
  insert into public.hotel_maintenance_work_order_events(hotel_id,work_order_id,event_type,event_note,actor_user_id)
  values(v_order.hotel_id,v_order.id,'assigned','Assigned '||p_assignment_role||' staff member '||p_staff_id::text,auth.uid());
  return v_assignment;
end;
$assign$;

create or replace function public.hotel_update_maintenance_work_order(
  p_work_order_id uuid,p_status text default null,p_actual_cost numeric default null,
  p_resolution_notes text default null,p_resolution_code text default null
) returns public.hotel_maintenance_work_orders
language plpgsql security definer set search_path=''
as $update$
declare v_order public.hotel_maintenance_work_orders; v_old text;
begin
  if auth.uid() is null then raise exception 'Authentication required' using errcode='28000'; end if;
  select * into v_order from public.hotel_maintenance_work_orders where id=p_work_order_id for update;
  if not found then raise exception 'Work order not found' using errcode='P0002'; end if;
  if not public.has_hotel_admin_access(v_order.hotel_id) then
    raise exception 'Hotel administrator access required' using errcode='42501';
  end if;
  v_old:=v_order.status;
  if p_status is not null and p_status not in ('open','in_progress','completed','cancelled') then
    raise exception 'Invalid work order status' using errcode='22023';
  end if;
  if p_status is not null and p_status<>v_old and not (
    (v_old='open' and p_status in ('in_progress','cancelled')) or
    (v_old='in_progress' and p_status in ('completed','cancelled','open'))
  ) then raise exception 'Invalid work order status transition' using errcode='55000'; end if;
  if p_actual_cost is not null and p_actual_cost<0 then raise exception 'Actual cost cannot be negative' using errcode='22023'; end if;
  if p_resolution_code is not null and p_resolution_code not in ('repaired','replaced','adjusted','no_fault_found','deferred','other') then
    raise exception 'Invalid resolution code' using errcode='22023';
  end if;
  update public.hotel_maintenance_work_orders set
    status=coalesce(p_status,status),actual_cost=coalesce(p_actual_cost,actual_cost),
    resolution_notes=coalesce(p_resolution_notes,resolution_notes),
    resolution_code=coalesce(p_resolution_code,resolution_code),
    closed_by=case when p_status in ('completed','cancelled') then auth.uid() else closed_by end,
    completed_at=case when p_status='completed' then now() when p_status='open' then null else completed_at end,
    updated_at=now()
  where id=v_order.id returning * into v_order;
  if v_old is distinct from v_order.status then
    insert into public.hotel_maintenance_work_order_events(hotel_id,work_order_id,event_type,from_status,to_status,actor_user_id)
    values(v_order.hotel_id,v_order.id,case when v_order.status='completed' then 'completed' when v_order.status='cancelled' then 'cancelled' else 'status_changed' end,v_old,v_order.status,auth.uid());
  elsif p_actual_cost is not null or p_resolution_notes is not null then
    insert into public.hotel_maintenance_work_order_events(hotel_id,work_order_id,event_type,event_note,actor_user_id)
    values(v_order.hotel_id,v_order.id,case when p_actual_cost is not null then 'cost_updated' else 'note_added' end,coalesce(p_resolution_notes,'Actual cost updated'),auth.uid());
  end if;
  if v_order.asset_id is not null then
    update public.hotel_maintenance_assets set
      asset_status=case
        when exists(select 1 from public.hotel_maintenance_work_orders other
          where other.hotel_id=v_order.hotel_id and other.asset_id=v_order.asset_id
            and other.id<>v_order.id and other.status in ('open','in_progress'))
          then 'under_maintenance'
        when v_order.status in ('completed','cancelled') then 'operational'
        else 'under_maintenance' end,
      updated_at=now()
    where hotel_id=v_order.hotel_id and id=v_order.asset_id and asset_status<>'retired';
  end if;
  return v_order;
end;
$update$;

create or replace function public.hotel_generate_preventive_maintenance_orders(
  p_hotel_id uuid,p_through timestamptz default now()
) returns integer
language plpgsql security definer set search_path=''
as $generate$
declare s public.hotel_preventive_maintenance_schedules; v_count integer:=0;
        v_number text; v_room uuid;
begin
  if auth.uid() is null or not public.has_hotel_admin_access(p_hotel_id) then
    raise exception 'Hotel administrator access required' using errcode='42501';
  end if;
  for s in select * from public.hotel_preventive_maintenance_schedules
    where hotel_id=p_hotel_id and is_active and next_due_at<=p_through
    order by next_due_at for update
  loop
    v_room:=coalesce(s.room_id,(select room_id from public.hotel_maintenance_assets where hotel_id=s.hotel_id and id=s.asset_id));
    v_number:='WO-'||to_char(now(),'YYMMDD')||'-'||upper(substr(replace(gen_random_uuid()::text,'-',''),1,8));
    insert into public.hotel_maintenance_work_orders(
      hotel_id,room_id,work_order_number,title,issue_description,status,priority,
      assigned_staff_id,estimated_cost,created_by,category,asset_id,due_at,scheduled_for,source
    ) values (
      s.hotel_id,v_room,
      v_number,s.title,coalesce(s.instructions,'Preventive maintenance due for registered asset.'),'open',
      s.priority,s.assigned_staff_id,s.estimated_cost,auth.uid(),s.category,s.asset_id,s.next_due_at,s.next_due_at,'preventive'
    );
    v_count:=v_count+1;
    update public.hotel_preventive_maintenance_schedules set
      last_generated_at=s.next_due_at,
      next_due_at=case s.recurrence
        when 'daily' then s.next_due_at+make_interval(days=>s.interval_count)
        when 'weekly' then s.next_due_at+make_interval(days=>7*s.interval_count)
        when 'monthly' then s.next_due_at+make_interval(months=>s.interval_count)
        when 'quarterly' then s.next_due_at+make_interval(months=>3*s.interval_count)
        else s.next_due_at+make_interval(years=>s.interval_count) end,
      updated_at=now()
    where id=s.id;
  end loop;
  return v_count;
end;
$generate$;

-- Work orders may be property-wide (room_id NULL); the legacy room-state trigger safely ignores a NULL room.
revoke all on function public.hotel_report_maintenance_issue(uuid,uuid,uuid,text,text,text,text) from public,anon;
revoke all on function public.hotel_convert_maintenance_request(uuid,uuid,timestamptz,numeric) from public,anon;
revoke all on function public.hotel_assign_maintenance_technician(uuid,uuid,text) from public,anon;
revoke all on function public.hotel_update_maintenance_work_order(uuid,text,numeric,text,text) from public,anon;
revoke all on function public.hotel_generate_preventive_maintenance_orders(uuid,timestamptz) from public,anon;
grant execute on function public.hotel_report_maintenance_issue(uuid,uuid,uuid,text,text,text,text) to authenticated;
grant execute on function public.hotel_convert_maintenance_request(uuid,uuid,timestamptz,numeric) to authenticated;
grant execute on function public.hotel_assign_maintenance_technician(uuid,uuid,text) to authenticated;
grant execute on function public.hotel_update_maintenance_work_order(uuid,text,numeric,text,text) to authenticated;
grant execute on function public.hotel_generate_preventive_maintenance_orders(uuid,timestamptz) to authenticated;

commit;
