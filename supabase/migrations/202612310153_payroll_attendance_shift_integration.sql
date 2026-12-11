-- PR2: integrate Web POS attendance/clock events with payroll, shifts, leave and approvals.
begin;

create table if not exists public.payroll_shifts (
 id uuid primary key default gen_random_uuid(),
 restaurant_id uuid not null references public.restaurants(id) on delete restrict,
 name text not null check(char_length(trim(name)) between 2 and 100),
 starts_at time not null, ends_at time not null,
 break_minutes integer not null default 0 check(break_minutes between 0 and 600),
 grace_minutes integer not null default 0 check(grace_minutes between 0 and 240),
 expected_minutes integer generated always as (
   greatest(0, (case when ends_at > starts_at
     then extract(epoch from (ends_at-starts_at))/60
     else extract(epoch from (ends_at-starts_at+interval '24 hours'))/60 end)::integer - break_minutes)
 ) stored,
 is_active boolean not null default true,
 created_by uuid not null default auth.uid() references auth.users(id) on delete restrict,
 created_at timestamptz not null default now(), updated_at timestamptz not null default now(),
 unique(restaurant_id,id), unique(restaurant_id,name),
 check(starts_at<>ends_at)
);

create table if not exists public.payroll_shift_assignments (
 id uuid primary key default gen_random_uuid(),
 restaurant_id uuid not null,
 employee_salary_profile_id uuid not null,
 shift_id uuid not null,
 day_of_week smallint not null check(day_of_week between 0 and 6),
 effective_from date not null default current_date,
 effective_to date,
 is_weekly_off boolean not null default false,
 created_by uuid not null default auth.uid() references auth.users(id) on delete restrict,
 created_at timestamptz not null default now(), updated_at timestamptz not null default now(),
 foreign key(restaurant_id,employee_salary_profile_id)
  references public.payroll_employee_salary_profiles(restaurant_id,id) on delete cascade,
 foreign key(restaurant_id,shift_id)
  references public.payroll_shifts(restaurant_id,id) on delete restrict,
 check(effective_to is null or effective_to>=effective_from),
 check(not is_weekly_off or shift_id is not null)
);
create index if not exists payroll_shift_assignments_lookup
 on public.payroll_shift_assignments(restaurant_id,employee_salary_profile_id,day_of_week,effective_from,effective_to);

create table if not exists public.payroll_attendance_records (
 id uuid primary key default gen_random_uuid(),
 restaurant_id uuid not null,
 employee_salary_profile_id uuid not null,
 source_attendance_id uuid,
 attendance_date date not null,
 clock_in timestamptz,
 clock_out timestamptz,
 attendance_status text not null default 'present'
  check(attendance_status in ('present','absent','half_day','on_leave','weekly_off','holiday')),
 late_minutes integer not null default 0 check(late_minutes>=0),
 early_departure_minutes integer not null default 0 check(early_departure_minutes>=0),
 overtime_minutes integer not null default 0 check(overtime_minutes>=0),
 is_weekly_off boolean not null default false,
 notes text not null default '',
 recorded_by uuid references auth.users(id) on delete set null,
 created_at timestamptz not null default now(), updated_at timestamptz not null default now(),
 foreign key(restaurant_id,employee_salary_profile_id)
  references public.payroll_employee_salary_profiles(restaurant_id,id) on delete cascade,
 foreign key(restaurant_id,source_attendance_id)
  references public.web_pos_attendance(restaurant_id,id) on delete set null,
 unique(restaurant_id,id),
 unique(restaurant_id,source_attendance_id),
 unique(restaurant_id,employee_salary_profile_id,attendance_date),
 check(clock_out is null or clock_in is null or clock_out>=clock_in)
);
create index if not exists payroll_attendance_employee_date
 on public.payroll_attendance_records(restaurant_id,employee_salary_profile_id,attendance_date desc);

create table if not exists public.payroll_leave_types (
 id uuid primary key default gen_random_uuid(),
 restaurant_id uuid not null references public.restaurants(id) on delete restrict,
 name text not null check(char_length(trim(name)) between 2 and 80),
 is_paid boolean not null default true,
 annual_allowance numeric(6,2) not null default 0 check(annual_allowance>=0),
 is_active boolean not null default true,
 created_by uuid not null default auth.uid() references auth.users(id) on delete restrict,
 created_at timestamptz not null default now(), updated_at timestamptz not null default now(),
 unique(restaurant_id,id), unique(restaurant_id,name)
);

create table if not exists public.payroll_leave_requests (
 id uuid primary key default gen_random_uuid(),
 restaurant_id uuid not null,
 employee_salary_profile_id uuid not null,
 leave_type_id uuid not null,
 starts_on date not null, ends_on date not null,
 day_units numeric(5,2) not null default 1 check(day_units>0 and day_units<=366),
 reason text not null default '',
 status text not null default 'pending' check(status in ('pending','approved','rejected','cancelled')),
 is_paid boolean not null,
 requested_by uuid references auth.users(id) on delete set null,
 reviewed_by uuid references auth.users(id) on delete set null,
 reviewed_at timestamptz, review_note text not null default '',
 created_at timestamptz not null default now(), updated_at timestamptz not null default now(),
 foreign key(restaurant_id,employee_salary_profile_id)
  references public.payroll_employee_salary_profiles(restaurant_id,id) on delete cascade,
 foreign key(restaurant_id,leave_type_id)
  references public.payroll_leave_types(restaurant_id,id) on delete restrict,
 check(ends_on>=starts_on),
 check((status in ('pending','cancelled') and reviewed_at is null) or
       (status in ('approved','rejected') and reviewed_at is not null))
);
create index if not exists payroll_leave_requests_employee_dates
 on public.payroll_leave_requests(restaurant_id,employee_salary_profile_id,starts_on,ends_on);

create table if not exists public.payroll_attendance_corrections (
 id uuid primary key default gen_random_uuid(),
 restaurant_id uuid not null,
 attendance_record_id uuid not null,
 requested_clock_in timestamptz,
 requested_clock_out timestamptz,
 reason text not null check(char_length(trim(reason)) between 3 and 1000),
 status text not null default 'pending' check(status in ('pending','approved','rejected')),
 requested_by uuid references auth.users(id) on delete set null,
 reviewed_by uuid references auth.users(id) on delete set null,
 reviewed_at timestamptz, review_note text not null default '',
 created_at timestamptz not null default now(),
 foreign key(restaurant_id,attendance_record_id)
  references public.payroll_attendance_records(restaurant_id,id) on delete cascade,
 check(requested_clock_out is null or requested_clock_in is null or requested_clock_out>=requested_clock_in),
 check((status='pending' and reviewed_at is null) or (status in ('approved','rejected') and reviewed_at is not null))
);
create index if not exists payroll_attendance_corrections_pending
 on public.payroll_attendance_corrections(restaurant_id,status,created_at desc);

-- Calculate late arrival, early departure and overtime from the effective shift assignment.
create or replace function public.refresh_payroll_attendance_metrics(p_record_id uuid)
returns void language plpgsql security definer set search_path=''
as $$
declare v public.payroll_attendance_records%rowtype;
        s public.payroll_shifts%rowtype;
        a public.payroll_shift_assignments%rowtype;
        v_expected_start timestamptz;
        v_expected_end timestamptz;
        v_worked integer;
begin
 select * into v from public.payroll_attendance_records where id=p_record_id;
 if not found then return; end if;
 select * into a from public.payroll_shift_assignments
  where restaurant_id=v.restaurant_id and employee_salary_profile_id=v.employee_salary_profile_id
   and day_of_week=extract(dow from v.attendance_date)::integer
   and effective_from<=v.attendance_date and (effective_to is null or effective_to>=v.attendance_date)
  order by effective_from desc limit 1;
 if not found then
  update public.payroll_attendance_records set late_minutes=0,early_departure_minutes=0,overtime_minutes=0,is_weekly_off=false where id=p_record_id;
  return;
 end if;
 if a.is_weekly_off then
  update public.payroll_attendance_records set is_weekly_off=true,attendance_status='weekly_off',
    late_minutes=0,early_departure_minutes=0,
    overtime_minutes=case when clock_in is not null and clock_out is not null then greatest(0,extract(epoch from (clock_out-clock_in))/60)::integer else 0 end
   where id=p_record_id;
  return;
 end if;
 select * into s from public.payroll_shifts where restaurant_id=a.restaurant_id and id=a.shift_id;
 v_expected_start:=v.attendance_date+s.starts_at;
 v_expected_end:=v.attendance_date+s.ends_at;
 if s.ends_at<s.starts_at then v_expected_end:=v_expected_end+interval '1 day'; end if;
 v_worked:=case when v.clock_in is not null and v.clock_out is not null
   then greatest(0,extract(epoch from (v.clock_out-v.clock_in))/60)::integer-s.break_minutes else 0 end;
 update public.payroll_attendance_records set
  is_weekly_off=false,
  late_minutes=case when v.clock_in is null then 0 else greatest(0,ceil(extract(epoch from (v.clock_in-(v_expected_start+make_interval(mins=>s.grace_minutes)))/60))::integer) end,
  early_departure_minutes=case when v.clock_out is null then 0 else greatest(0,ceil(extract(epoch from (v_expected_end-v.clock_out)/60))::integer) end,
  overtime_minutes=case when v.clock_out is null then 0 else greatest(0,v_worked-s.expected_minutes) end
 where id=p_record_id;
end;
$$;

-- Mirror existing Web POS clock events into payroll without requiring a second clock-in action.
create or replace function public.sync_web_pos_attendance_to_payroll()
returns trigger language plpgsql security definer set search_path=''
as $$
declare v_profile_id uuid;
begin
 select p.id into v_profile_id
 from public.web_pos_staff s
 join public.payroll_employee_salary_profiles p
  on p.restaurant_id=s.restaurant_id and p.auth_user_id=s.auth_user_id
 where s.restaurant_id=new.restaurant_id and s.id=new.staff_id
   and p.employment_status='active'
 limit 1;
 if v_profile_id is null then return new; end if;
 insert into public.payroll_attendance_records(
  restaurant_id,employee_salary_profile_id,source_attendance_id,attendance_date,
  clock_in,clock_out,notes,recorded_by)
 values(new.restaurant_id,v_profile_id,new.id,(new.clock_in at time zone 'UTC')::date,
  new.clock_in,new.clock_out,concat_ws(' ',nullif(new.clock_in_note,''),nullif(new.clock_out_note,'')),new.recorded_by)
 on conflict(restaurant_id,source_attendance_id) do update set
  clock_in=excluded.clock_in,clock_out=excluded.clock_out,notes=excluded.notes,updated_at=now();
 perform public.refresh_payroll_attendance_metrics(
  (select id from public.payroll_attendance_records where restaurant_id=new.restaurant_id and source_attendance_id=new.id));
 return new;
end;
$$;
drop trigger if exists payroll_sync_web_pos_attendance on public.web_pos_attendance;
create trigger payroll_sync_web_pos_attendance
 after insert or update of clock_in,clock_out,clock_in_note,clock_out_note
 on public.web_pos_attendance for each row execute function public.sync_web_pos_attendance_to_payroll();

-- SECURITY DEFINER lookup avoids the employee-profile RLS policy blocking self-service checks.
create or replace function public.is_own_payroll_profile(p_restaurant_id uuid,p_profile_id uuid)
returns boolean language sql stable security definer set search_path=''
as $
 select exists(select 1 from public.payroll_employee_salary_profiles p
  where p.restaurant_id=p_restaurant_id and p.id=p_profile_id and p.auth_user_id=(select auth.uid()));
$;
revoke all on function public.is_own_payroll_profile(uuid,uuid) from public,anon;
grant execute on function public.is_own_payroll_profile(uuid,uuid) to authenticated,service_role;

-- Employees can request leave/corrections for their own linked profile; only payroll managers approve.
alter table public.payroll_shifts enable row level security;
alter table public.payroll_shift_assignments enable row level security;
alter table public.payroll_attendance_records enable row level security;
alter table public.payroll_leave_types enable row level security;
alter table public.payroll_leave_requests enable row level security;
alter table public.payroll_attendance_corrections enable row level security;

create policy payroll_shifts_read on public.payroll_shifts for select to authenticated using(public.can_manage_payroll(restaurant_id));
create policy payroll_shifts_manage on public.payroll_shifts for all to authenticated using(public.can_manage_payroll(restaurant_id)) with check(public.can_manage_payroll(restaurant_id) and created_by=(select auth.uid()));
create policy payroll_shift_assignments_read on public.payroll_shift_assignments for select to authenticated using(public.can_manage_payroll(restaurant_id));
create policy payroll_shift_assignments_manage on public.payroll_shift_assignments for all to authenticated using(public.can_manage_payroll(restaurant_id)) with check(public.can_manage_payroll(restaurant_id) and created_by=(select auth.uid()));

create policy payroll_attendance_read on public.payroll_attendance_records for select to authenticated
 using(public.can_manage_payroll(restaurant_id) or public.is_own_payroll_profile(restaurant_id,employee_salary_profile_id));
create policy payroll_attendance_manage on public.payroll_attendance_records for all to authenticated
 using(public.can_manage_payroll(restaurant_id)) with check(public.can_manage_payroll(restaurant_id));

create policy payroll_leave_types_read on public.payroll_leave_types for select to authenticated using(public.can_manage_payroll(restaurant_id));
create policy payroll_leave_types_manage on public.payroll_leave_types for all to authenticated using(public.can_manage_payroll(restaurant_id)) with check(public.can_manage_payroll(restaurant_id) and created_by=(select auth.uid()));
create policy payroll_leave_requests_read on public.payroll_leave_requests for select to authenticated
 using(public.can_manage_payroll(restaurant_id) or public.is_own_payroll_profile(restaurant_id,employee_salary_profile_id));
create policy payroll_leave_requests_insert on public.payroll_leave_requests for insert to authenticated
 with check(status='pending' and requested_by=(select auth.uid()) and exists(select 1 from public.payroll_employee_salary_profiles p where p.restaurant_id=payroll_leave_requests.restaurant_id and p.id=payroll_leave_requests.employee_salary_profile_id and p.auth_user_id=(select auth.uid())) and exists(select 1 from public.payroll_leave_types t where t.restaurant_id=payroll_leave_requests.restaurant_id and t.id=payroll_leave_requests.leave_type_id and t.is_active and t.is_paid=payroll_leave_requests.is_paid));
create policy payroll_leave_requests_manage on public.payroll_leave_requests for update to authenticated
 using(public.can_manage_payroll(restaurant_id)) with check(public.can_manage_payroll(restaurant_id) and reviewed_by=(select auth.uid()) and reviewed_at is not null and status in ('approved','rejected'));
create policy payroll_corrections_read on public.payroll_attendance_corrections for select to authenticated
 using(public.can_manage_payroll(restaurant_id) or exists(select 1 from public.payroll_attendance_records a where a.restaurant_id=payroll_attendance_corrections.restaurant_id and a.id=payroll_attendance_corrections.attendance_record_id and public.is_own_payroll_profile(a.restaurant_id,a.employee_salary_profile_id)));
create policy payroll_corrections_insert on public.payroll_attendance_corrections for insert to authenticated
 with check(status='pending' and requested_by=(select auth.uid()) and exists(select 1 from public.payroll_attendance_records a where a.restaurant_id=payroll_attendance_corrections.restaurant_id and a.id=payroll_attendance_corrections.attendance_record_id and public.is_own_payroll_profile(a.restaurant_id,a.employee_salary_profile_id)));
create policy payroll_corrections_manage on public.payroll_attendance_corrections for update to authenticated
 using(public.can_manage_payroll(restaurant_id)) with check(public.can_manage_payroll(restaurant_id) and reviewed_by=(select auth.uid()) and reviewed_at is not null and status in ('approved','rejected'));

revoke all on public.payroll_shifts,public.payroll_shift_assignments,public.payroll_attendance_records,
 public.payroll_leave_types,public.payroll_leave_requests,public.payroll_attendance_corrections from anon;
grant select,insert,update,delete on public.payroll_shifts,public.payroll_shift_assignments,
 public.payroll_attendance_records,public.payroll_leave_types,public.payroll_leave_requests,
 public.payroll_attendance_corrections to authenticated;
grant all on public.payroll_shifts,public.payroll_shift_assignments,public.payroll_attendance_records,
 public.payroll_leave_types,public.payroll_leave_requests,public.payroll_attendance_corrections to service_role;
revoke all on function public.refresh_payroll_attendance_metrics(uuid) from public,anon,authenticated;
revoke all on function public.sync_web_pos_attendance_to_payroll() from public,anon,authenticated;
grant execute on function public.refresh_payroll_attendance_metrics(uuid) to service_role;

-- Audit the administrative records using the common payroll audit ledger.
drop trigger if exists payroll_shifts_audit on public.payroll_shifts;
create trigger payroll_shifts_audit before insert or update or delete on public.payroll_shifts for each row execute function public.audit_payroll_change();
drop trigger if exists payroll_shift_assignments_audit on public.payroll_shift_assignments;
create trigger payroll_shift_assignments_audit before insert or update or delete on public.payroll_shift_assignments for each row execute function public.audit_payroll_change();
drop trigger if exists payroll_attendance_records_audit on public.payroll_attendance_records;
create trigger payroll_attendance_records_audit before insert or update or delete on public.payroll_attendance_records for each row execute function public.audit_payroll_change();
drop trigger if exists payroll_leave_types_audit on public.payroll_leave_types;
create trigger payroll_leave_types_audit before insert or update or delete on public.payroll_leave_types for each row execute function public.audit_payroll_change();
drop trigger if exists payroll_leave_requests_audit on public.payroll_leave_requests;
create trigger payroll_leave_requests_audit before insert or update or delete on public.payroll_leave_requests for each row execute function public.audit_payroll_change();
drop trigger if exists payroll_attendance_corrections_audit on public.payroll_attendance_corrections;
create trigger payroll_attendance_corrections_audit before insert or update or delete on public.payroll_attendance_corrections for each row execute function public.audit_payroll_change();

commit;
