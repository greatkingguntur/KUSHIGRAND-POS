begin;
create table if not exists public.web_pos_staff (
 id uuid primary key default gen_random_uuid(),restaurant_id uuid not null references public.restaurants(id) on delete cascade,
 auth_user_id uuid references auth.users(id) on delete set null,full_name text not null check(char_length(trim(full_name)) between 1 and 120),
 employee_code text,email text,phone text,role text not null check(role in ('manager','server','cashier','kitchen')),
 is_active boolean not null default true,created_by uuid not null default auth.uid() references auth.users(id),created_at timestamptz not null default now(),updated_at timestamptz not null default now(),
 unique(restaurant_id,id)
);
create unique index if not exists web_pos_staff_auth_user_uidx on public.web_pos_staff(restaurant_id,auth_user_id) where auth_user_id is not null;
create unique index if not exists web_pos_staff_employee_code_uidx on public.web_pos_staff(restaurant_id,employee_code) where employee_code is not null;
create table if not exists public.web_pos_shifts (
 id uuid primary key default gen_random_uuid(),restaurant_id uuid not null references public.restaurants(id) on delete cascade,
 name text not null check(char_length(trim(name)) between 1 and 80),starts_at time not null,ends_at time not null,
 break_minutes integer not null default 0 check(break_minutes between 0 and 600),is_active boolean not null default true,
 created_by uuid not null default auth.uid() references auth.users(id),created_at timestamptz not null default now(),unique(restaurant_id,id),
 check(starts_at<>ends_at)
);
create table if not exists public.web_pos_shift_assignments (
 id uuid primary key default gen_random_uuid(),restaurant_id uuid not null,staff_id uuid not null,shift_id uuid not null,
 shift_date date not null,notes text not null default '',created_by uuid not null default auth.uid() references auth.users(id),created_at timestamptz not null default now(),
 foreign key(restaurant_id,staff_id) references public.web_pos_staff(restaurant_id,id) on delete cascade,
 foreign key(restaurant_id,shift_id) references public.web_pos_shifts(restaurant_id,id) on delete cascade,
 unique(restaurant_id,staff_id,shift_date,shift_id)
);
create table if not exists public.web_pos_attendance (
 id uuid primary key default gen_random_uuid(),restaurant_id uuid not null,staff_id uuid not null,
 clock_in timestamptz not null default now(),clock_out timestamptz,clock_in_note text not null default '',clock_out_note text not null default '',
 recorded_by uuid references auth.users(id),created_at timestamptz not null default now(),
 foreign key(restaurant_id,staff_id) references public.web_pos_staff(restaurant_id,id) on delete cascade,
 check(clock_out is null or clock_out>=clock_in)
);
create unique index if not exists web_pos_attendance_one_open_shift on public.web_pos_attendance(restaurant_id,staff_id) where clock_out is null;
create index if not exists web_pos_attendance_history on public.web_pos_attendance(restaurant_id,clock_in desc);
do $$ declare t text; begin
 foreach t in array array['web_pos_staff','web_pos_shifts','web_pos_shift_assignments','web_pos_attendance'] loop
  execute format('alter table public.%I enable row level security',t);
  execute format('revoke all on public.%I from anon',t);
  execute format('grant select,insert,update,delete on public.%I to authenticated',t);
 end loop;
end $$;
drop policy if exists web_pos_staff_read on public.web_pos_staff;
create policy web_pos_staff_read on public.web_pos_staff for select to authenticated using(public.is_restaurant_member(restaurant_id));
drop policy if exists web_pos_staff_manage on public.web_pos_staff;
create policy web_pos_staff_manage on public.web_pos_staff for all to authenticated using(public.has_restaurant_role(restaurant_id,array['owner','manager'])) with check(public.has_restaurant_role(restaurant_id,array['owner','manager']) and created_by=auth.uid());
drop policy if exists web_pos_shifts_read on public.web_pos_shifts;
create policy web_pos_shifts_read on public.web_pos_shifts for select to authenticated using(public.is_restaurant_member(restaurant_id));
drop policy if exists web_pos_shifts_manage on public.web_pos_shifts;
create policy web_pos_shifts_manage on public.web_pos_shifts for all to authenticated using(public.has_restaurant_role(restaurant_id,array['owner','manager'])) with check(public.has_restaurant_role(restaurant_id,array['owner','manager']) and created_by=auth.uid());
drop policy if exists web_pos_assignments_read on public.web_pos_shift_assignments;
create policy web_pos_assignments_read on public.web_pos_shift_assignments for select to authenticated using(public.is_restaurant_member(restaurant_id));
drop policy if exists web_pos_assignments_manage on public.web_pos_shift_assignments;
create policy web_pos_assignments_manage on public.web_pos_shift_assignments for all to authenticated using(public.has_restaurant_role(restaurant_id,array['owner','manager'])) with check(public.has_restaurant_role(restaurant_id,array['owner','manager']) and created_by=auth.uid());
drop policy if exists web_pos_attendance_read on public.web_pos_attendance;
create policy web_pos_attendance_read on public.web_pos_attendance for select to authenticated using(public.is_restaurant_member(restaurant_id));
drop policy if exists web_pos_attendance_admin on public.web_pos_attendance;
create policy web_pos_attendance_admin on public.web_pos_attendance for all to authenticated using(public.has_restaurant_role(restaurant_id,array['owner','manager'])) with check(public.has_restaurant_role(restaurant_id,array['owner','manager']));
create or replace function public.web_pos_clock_in(p_restaurant_id uuid,p_staff_id uuid,p_note text default '')
returns uuid language plpgsql security definer set search_path=public,pg_temp as $$
declare v_id uuid;
begin
 if auth.uid() is null or not exists(select 1 from public.web_pos_staff s where s.id=p_staff_id and s.restaurant_id=p_restaurant_id and s.is_active and s.auth_user_id=auth.uid()) then
  raise exception 'Active staff profile is not linked to the signed-in user';
 end if;
 insert into public.web_pos_attendance(restaurant_id,staff_id,clock_in_note,recorded_by)
 values(p_restaurant_id,p_staff_id,left(coalesce(p_note,''),500),auth.uid()) returning id into v_id;
 return v_id;
exception when unique_violation then raise exception 'You are already clocked in';
end; $$;
create or replace function public.web_pos_clock_out(p_restaurant_id uuid,p_staff_id uuid,p_note text default '')
returns timestamptz language plpgsql security definer set search_path=public,pg_temp as $$
declare v_time timestamptz;
begin
 if auth.uid() is null or not exists(select 1 from public.web_pos_staff s where s.id=p_staff_id and s.restaurant_id=p_restaurant_id and s.is_active and s.auth_user_id=auth.uid()) then
  raise exception 'Active staff profile is not linked to the signed-in user';
 end if;
 update public.web_pos_attendance set clock_out=now(),clock_out_note=left(coalesce(p_note,''),500)
 where restaurant_id=p_restaurant_id and staff_id=p_staff_id and clock_out is null returning clock_out into v_time;
 if v_time is null then raise exception 'No active clock-in was found'; end if;
 return v_time;
end; $$;
revoke all on function public.web_pos_clock_in(uuid,uuid,text) from public,anon;
revoke all on function public.web_pos_clock_out(uuid,uuid,text) from public,anon;
grant execute on function public.web_pos_clock_in(uuid,uuid,text) to authenticated;
grant execute on function public.web_pos_clock_out(uuid,uuid,text) to authenticated;
commit;