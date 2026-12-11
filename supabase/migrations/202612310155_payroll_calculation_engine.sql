-- PR4: deterministic payroll calculation runs, attendance proration, overtime and approved adjustments.
begin;
create table if not exists public.payroll_calculation_settings (
 id uuid primary key default gen_random_uuid(), restaurant_id uuid not null references public.restaurants(id) on delete restrict,
 standard_work_minutes integer not null default 480 check(standard_work_minutes between 60 and 1440),
 overtime_multiplier numeric(6,3) not null default 1.5 check(overtime_multiplier between 1 and 5),
 currency_rounding_scale smallint not null default 2 check(currency_rounding_scale between 0 and 4),
 created_by uuid not null default auth.uid() references auth.users(id) on delete restrict,
 created_at timestamptz not null default now(), updated_at timestamptz not null default now(),
 unique(restaurant_id), unique(restaurant_id,id)
);
create table if not exists public.payroll_employee_payroll_adjustments (
 id uuid primary key default gen_random_uuid(), restaurant_id uuid not null, employee_salary_profile_id uuid not null,
 adjustment_type text not null check(adjustment_type in ('bonus','incentive','adjustment','advance','loan')),
 direction text not null check(direction in ('earning','deduction')), amount numeric(14,2) not null check(amount>0),
 currency_code text not null default 'INR' check(currency_code ~ '^[A-Z]{3}$'),
 apply_period_start date not null, description text not null default '',
 status text not null default 'pending' check(status in ('pending','approved','rejected','applied','cancelled')),
 approved_by uuid references auth.users(id) on delete set null, approved_at timestamptz,
 applied_run_id uuid, created_by uuid not null default auth.uid() references auth.users(id) on delete restrict,
 created_at timestamptz not null default now(), updated_at timestamptz not null default now(),
 foreign key(restaurant_id,employee_salary_profile_id) references public.payroll_employee_salary_profiles(restaurant_id,id) on delete cascade,
 check((status in ('pending','rejected','cancelled') and approved_at is null) or (status in ('approved','applied') and approved_at is not null))
);
create index if not exists payroll_adjustments_period_employee on public.payroll_employee_payroll_adjustments(restaurant_id,apply_period_start,employee_salary_profile_id,status);
create table if not exists public.payroll_calculation_runs (
 id uuid primary key default gen_random_uuid(), restaurant_id uuid not null references public.restaurants(id) on delete restrict,
 period_start date not null, period_end date not null,
 status text not null default 'draft' check(status in ('draft','validated','finalized','void')),
 employee_count integer not null default 0 check(employee_count>=0),
 gross_total numeric(16,2) not null default 0, deduction_total numeric(16,2) not null default 0, net_total numeric(16,2) not null default 0,
 validation_errors jsonb not null default '[]'::jsonb check(jsonb_typeof(validation_errors)='array'),
 calculated_by uuid references auth.users(id) on delete set null, calculated_at timestamptz,
 validated_by uuid references auth.users(id) on delete set null, validated_at timestamptz,
 finalized_by uuid references auth.users(id) on delete set null, finalized_at timestamptz,
 created_at timestamptz not null default now(), updated_at timestamptz not null default now(),
 check(period_end>=period_start), unique(restaurant_id,period_start,period_end), unique(restaurant_id,id)
);
create table if not exists public.payroll_calculation_items (
 id uuid primary key default gen_random_uuid(), restaurant_id uuid not null, payroll_run_id uuid not null,
 employee_salary_profile_id uuid not null, salary_basis text not null check(salary_basis in ('monthly','daily','hourly')),
 currency_code text not null check(currency_code ~ '^[A-Z]{3}$'), period_days integer not null check(period_days>0),
 present_days numeric(8,2) not null default 0, unpaid_days numeric(8,2) not null default 0, paid_leave_days numeric(8,2) not null default 0,
 worked_minutes integer not null default 0, overtime_minutes integer not null default 0,
 basic_earned numeric(14,2) not null default 0, component_earnings numeric(14,2) not null default 0,
 overtime_earnings numeric(14,2) not null default 0, adjustment_earnings numeric(14,2) not null default 0,
 gross_pay numeric(14,2) not null default 0, absence_deductions numeric(14,2) not null default 0,
 component_deductions numeric(14,2) not null default 0, adjustment_deductions numeric(14,2) not null default 0,
 total_deductions numeric(14,2) not null default 0, net_pay numeric(14,2) not null default 0,
 calculation_details jsonb not null default '{}'::jsonb, created_at timestamptz not null default now(),
 foreign key(restaurant_id,payroll_run_id) references public.payroll_calculation_runs(restaurant_id,id) on delete cascade,
 foreign key(restaurant_id,employee_salary_profile_id) references public.payroll_employee_salary_profiles(restaurant_id,id) on delete restrict,
 unique(restaurant_id,payroll_run_id,employee_salary_profile_id)
);
create index if not exists payroll_calculation_items_employee_period on public.payroll_calculation_items(restaurant_id,employee_salary_profile_id,payroll_run_id);
alter table public.payroll_employee_payroll_adjustments add constraint payroll_adjustments_applied_run_fk foreign key(restaurant_id,applied_run_id) references public.payroll_calculation_runs(restaurant_id,id) on delete restrict;

create or replace function public.calculate_payroll_run(p_restaurant_id uuid,p_period_start date,p_period_end date)
returns uuid language plpgsql security definer set search_path=''
as $calc$
declare
 v_run public.payroll_calculation_runs%rowtype; v_settings public.payroll_calculation_settings%rowtype;
 v_profile public.payroll_employee_salary_profiles%rowtype; v_days integer;
 v_present numeric(8,2); v_unpaid numeric(8,2); v_paid_leave numeric(8,2);
 v_worked integer; v_overtime integer; v_basic numeric(14,2); v_component_earn numeric(14,2);
 v_component_deduct numeric(14,2); v_adjust_earn numeric(14,2); v_adjust_deduct numeric(14,2);
 v_absence_deduct numeric(14,2); v_hourly_rate numeric(14,4); v_overtime_pay numeric(14,2);
 v_gross numeric(14,2); v_deductions numeric(14,2); v_net numeric(14,2); v_currency text;
begin
 if not public.can_manage_payroll(p_restaurant_id) then raise exception 'Payroll manager access required' using errcode='42501'; end if;
 if p_period_start is null or p_period_end is null or p_period_end<p_period_start then raise exception 'Invalid payroll period'; end if;
 insert into public.payroll_calculation_settings(restaurant_id) values(p_restaurant_id) on conflict(restaurant_id) do nothing;
 select * into v_settings from public.payroll_calculation_settings where restaurant_id=p_restaurant_id;
 insert into public.payroll_calculation_runs(restaurant_id,period_start,period_end,calculated_by)
 values(p_restaurant_id,p_period_start,p_period_end,auth.uid()) on conflict(restaurant_id,period_start,period_end) do nothing;
 select * into v_run from public.payroll_calculation_runs where restaurant_id=p_restaurant_id and period_start=p_period_start and period_end=p_period_end for update;
 if v_run.status not in ('draft','validated') then raise exception 'Only draft or validated payroll runs can be recalculated'; end if;
 update public.payroll_calculation_runs set status='draft',validation_errors='[]'::jsonb,validated_by=null,validated_at=null where id=v_run.id;
 delete from public.payroll_calculation_items where restaurant_id=p_restaurant_id and payroll_run_id=v_run.id;
 v_days:=(p_period_end-p_period_start)+1;
 for v_profile in
  select p.* from public.payroll_employee_salary_profiles p
  where p.restaurant_id=p_restaurant_id and p.employment_status in ('active','on_leave')
   and p.effective_from<=p_period_end and (p.effective_to is null or p.effective_to>=p_period_start)
  order by p.employee_name
 loop
  v_currency:=v_profile.currency_code;
  select
   coalesce(sum(case when a.attendance_status='present' then 1 when a.attendance_status='half_day' then 0.5
    when a.attendance_status in ('weekly_off','holiday') then 1
    when a.attendance_status='on_leave' and exists(select 1 from public.payroll_leave_requests l
     where l.restaurant_id=a.restaurant_id and l.employee_salary_profile_id=a.employee_salary_profile_id
      and l.status='approved' and l.is_paid and a.attendance_date between l.starts_on and l.ends_on) then 1 else 0 end),0),
   coalesce(sum(case when a.attendance_status='absent' then 1 when a.attendance_status='half_day' then 0.5
    when a.attendance_status='on_leave' and not exists(select 1 from public.payroll_leave_requests l
     where l.restaurant_id=a.restaurant_id and l.employee_salary_profile_id=a.employee_salary_profile_id
      and l.status='approved' and l.is_paid and a.attendance_date between l.starts_on and l.ends_on) then 1 else 0 end),0),
   coalesce(sum(case when a.attendance_status='on_leave' and exists(select 1 from public.payroll_leave_requests l
     where l.restaurant_id=a.restaurant_id and l.employee_salary_profile_id=a.employee_salary_profile_id
      and l.status='approved' and l.is_paid and a.attendance_date between l.starts_on and l.ends_on) then 1 else 0 end),0),
   coalesce(sum(case when a.clock_in is not null and a.clock_out is not null then greatest(0,extract(epoch from (a.clock_out-a.clock_in))/60)::integer else 0 end),0)::integer,
   coalesce(sum(a.overtime_minutes),0)::integer
  into v_present,v_unpaid,v_paid_leave,v_worked,v_overtime
  from public.payroll_attendance_records a where a.restaurant_id=p_restaurant_id and a.employee_salary_profile_id=v_profile.id
   and a.attendance_date between p_period_start and p_period_end;
  if v_profile.salary_basis='monthly' then
   -- Keep contractual monthly basic intact; unpaid absence is deducted once below.
   v_basic:=round(v_profile.basic_salary,v_settings.currency_rounding_scale);
   v_hourly_rate:=v_profile.basic_salary/(v_days*v_settings.standard_work_minutes/60.0);
  elsif v_profile.salary_basis='daily' then
   v_basic:=round(v_profile.basic_salary*v_present,v_settings.currency_rounding_scale);
   v_hourly_rate:=v_profile.basic_salary/(v_settings.standard_work_minutes/60.0);
  else
   v_basic:=round(v_profile.basic_salary*greatest(0,v_worked-v_overtime)/60.0,v_settings.currency_rounding_scale);
   v_hourly_rate:=v_profile.basic_salary;
  end if;
  v_basic:=greatest(0,v_basic);
  v_absence_deduct:=case when v_profile.salary_basis='monthly' then round(v_profile.basic_salary*v_unpaid/v_days,v_settings.currency_rounding_scale) else 0 end;
  select coalesce(sum(case when c.component_type in ('earning','allowance') then
    case when ec.calculation_type='percentage' then (case c.percentage_of when 'basic' then v_basic else v_profile.gross_salary end)*ec.percentage/100
     else ec.amount end else 0 end),0),
   coalesce(sum(case when c.component_type='deduction' then
    case when ec.calculation_type='percentage' then (case c.percentage_of when 'basic' then v_basic else v_profile.gross_salary end)*ec.percentage/100
     else ec.amount end else 0 end),0)
  into v_component_earn,v_component_deduct
  from public.payroll_employee_salary_components ec join public.payroll_salary_components c
   on c.restaurant_id=ec.restaurant_id and c.id=ec.salary_component_id
  where ec.restaurant_id=p_restaurant_id and ec.employee_salary_profile_id=v_profile.id
   and ec.effective_from<=p_period_end and (ec.effective_to is null or ec.effective_to>=p_period_start) and c.is_active;
  select coalesce(sum(amount) filter(where direction='earning'),0),coalesce(sum(amount) filter(where direction='deduction'),0)
   into v_adjust_earn,v_adjust_deduct from public.payroll_employee_payroll_adjustments
   where restaurant_id=p_restaurant_id and employee_salary_profile_id=v_profile.id
    and apply_period_start between p_period_start and p_period_end and status='approved' and currency_code=v_currency;
  v_overtime_pay:=round((v_overtime/60.0)*v_hourly_rate*v_settings.overtime_multiplier,v_settings.currency_rounding_scale);
  v_gross:=round(v_basic+v_component_earn+v_overtime_pay+v_adjust_earn,v_settings.currency_rounding_scale);
  v_deductions:=round(v_absence_deduct+v_component_deduct+v_adjust_deduct,v_settings.currency_rounding_scale);
  v_net:=greatest(0,v_gross-v_deductions);
  insert into public.payroll_calculation_items(restaurant_id,payroll_run_id,employee_salary_profile_id,salary_basis,currency_code,
   period_days,present_days,unpaid_days,paid_leave_days,worked_minutes,overtime_minutes,basic_earned,component_earnings,
   overtime_earnings,adjustment_earnings,gross_pay,absence_deductions,component_deductions,adjustment_deductions,total_deductions,net_pay,calculation_details)
  values(p_restaurant_id,v_run.id,v_profile.id,v_profile.salary_basis,v_currency,v_days,v_present,v_unpaid,v_paid_leave,v_worked,v_overtime,
   v_basic,v_component_earn,v_overtime_pay,v_adjust_earn,v_gross,v_absence_deduct,v_component_deduct,v_adjust_deduct,v_deductions,v_net,
   jsonb_build_object('standard_work_minutes',v_settings.standard_work_minutes,'overtime_multiplier',v_settings.overtime_multiplier,
    'salary_basis',v_profile.salary_basis,'calculation_period_days',v_days,'method','attendance-prorated-v1'));
 end loop;
 update public.payroll_calculation_runs r set
  employee_count=(select count(*) from public.payroll_calculation_items i where i.restaurant_id=p_restaurant_id and i.payroll_run_id=r.id),
  gross_total=coalesce((select sum(gross_pay) from public.payroll_calculation_items i where i.restaurant_id=p_restaurant_id and i.payroll_run_id=r.id),0),
  deduction_total=coalesce((select sum(total_deductions) from public.payroll_calculation_items i where i.restaurant_id=p_restaurant_id and i.payroll_run_id=r.id),0),
  net_total=coalesce((select sum(net_pay) from public.payroll_calculation_items i where i.restaurant_id=p_restaurant_id and i.payroll_run_id=r.id),0),
  calculated_by=auth.uid(),calculated_at=now(),updated_at=now() where r.id=v_run.id;
 return v_run.id;
end;
$calc$;

create or replace function public.validate_payroll_run(p_run_id uuid)
returns boolean language plpgsql security definer set search_path=''
as $validate$
declare v public.payroll_calculation_runs%rowtype; e jsonb:='[]'::jsonb;
begin
 select * into v from public.payroll_calculation_runs where id=p_run_id for update;
 if not found then raise exception 'Payroll run not found'; end if;
 if not public.can_manage_payroll(v.restaurant_id) then raise exception 'Payroll manager access required' using errcode='42501'; end if;
 if v.status<>'draft' then raise exception 'Only draft payroll runs can be validated'; end if;
 if v.employee_count<>(select count(*) from public.payroll_calculation_items where restaurant_id=v.restaurant_id and payroll_run_id=v.id) then
  e:=e||jsonb_build_array('Employee count does not match calculation lines'); end if;
 if exists(select 1 from public.payroll_calculation_items i where i.restaurant_id=v.restaurant_id and i.payroll_run_id=v.id
  and (i.net_pay<0 or i.gross_pay<0 or i.total_deductions<0 or i.net_pay<>greatest(0,i.gross_pay-i.total_deductions))) then
  e:=e||jsonb_build_array('One or more payroll lines have invalid totals'); end if;
 if exists(select 1 from public.payroll_calculation_items i join public.payroll_employee_salary_profiles p
  on p.restaurant_id=i.restaurant_id and p.id=i.employee_salary_profile_id
  where i.restaurant_id=v.restaurant_id and i.payroll_run_id=v.id and i.currency_code<>p.currency_code) then
  e:=e||jsonb_build_array('Employee currency changed after calculation; recalculate the run'); end if;
 update public.payroll_calculation_runs set validation_errors=e,status=case when jsonb_array_length(e)=0 then 'validated' else 'draft' end,
  validated_by=case when jsonb_array_length(e)=0 then auth.uid() else null end,
  validated_at=case when jsonb_array_length(e)=0 then now() else null end,updated_at=now() where id=v.id;
 return jsonb_array_length(e)=0;
end;
$validate$;

create or replace function public.finalize_payroll_run(p_run_id uuid)
returns boolean language plpgsql security definer set search_path=''
as $finalize$
declare v public.payroll_calculation_runs%rowtype;
begin
 select * into v from public.payroll_calculation_runs where id=p_run_id for update;
 if not found then raise exception 'Payroll run not found'; end if;
 if not public.can_manage_payroll(v.restaurant_id) then raise exception 'Payroll manager access required' using errcode='42501'; end if;
 if v.status<>'validated' then raise exception 'Validate the payroll run before finalization'; end if;
 update public.payroll_employee_payroll_adjustments a set status='applied',applied_run_id=v.id,updated_at=now()
 where a.restaurant_id=v.restaurant_id and a.status='approved' and a.apply_period_start between v.period_start and v.period_end
  and exists(select 1 from public.payroll_calculation_items i where i.restaurant_id=a.restaurant_id and i.payroll_run_id=v.id and i.employee_salary_profile_id=a.employee_salary_profile_id);
 update public.payroll_calculation_runs set status='finalized',finalized_by=auth.uid(),finalized_at=now(),updated_at=now() where id=v.id;
 return true;
end;
$finalize$;

alter table public.payroll_calculation_settings enable row level security;
alter table public.payroll_employee_payroll_adjustments enable row level security;
alter table public.payroll_calculation_runs enable row level security;
alter table public.payroll_calculation_items enable row level security;
create policy payroll_calculation_settings_read on public.payroll_calculation_settings for select to authenticated using(public.can_manage_payroll(restaurant_id));
create policy payroll_calculation_settings_manage on public.payroll_calculation_settings for all to authenticated using(public.can_manage_payroll(restaurant_id)) with check(public.can_manage_payroll(restaurant_id) and created_by=(select auth.uid()));
create policy payroll_adjustments_read on public.payroll_employee_payroll_adjustments for select to authenticated using(public.can_manage_payroll(restaurant_id));
create policy payroll_adjustments_manage on public.payroll_employee_payroll_adjustments for all to authenticated using(public.can_manage_payroll(restaurant_id)) with check(public.can_manage_payroll(restaurant_id) and created_by=(select auth.uid()));
create policy payroll_runs_read on public.payroll_calculation_runs for select to authenticated using(public.can_manage_payroll(restaurant_id));
create policy payroll_runs_manage on public.payroll_calculation_runs for all to authenticated using(public.can_manage_payroll(restaurant_id)) with check(public.can_manage_payroll(restaurant_id));
create policy payroll_items_read on public.payroll_calculation_items for select to authenticated using(public.can_manage_payroll(restaurant_id));
revoke all on public.payroll_calculation_settings,public.payroll_employee_payroll_adjustments,public.payroll_calculation_runs,public.payroll_calculation_items from anon;
grant select,insert,update,delete on public.payroll_calculation_settings,public.payroll_employee_payroll_adjustments to authenticated;
grant select on public.payroll_calculation_runs,public.payroll_calculation_items to authenticated;
grant all on public.payroll_calculation_settings,public.payroll_employee_payroll_adjustments,public.payroll_calculation_runs,public.payroll_calculation_items to service_role;
revoke all on function public.calculate_payroll_run(uuid,date,date) from public,anon,authenticated;
revoke all on function public.validate_payroll_run(uuid) from public,anon,authenticated;
revoke all on function public.finalize_payroll_run(uuid) from public,anon,authenticated;
grant execute on function public.calculate_payroll_run(uuid,date,date) to authenticated,service_role;
grant execute on function public.validate_payroll_run(uuid) to authenticated,service_role;
grant execute on function public.finalize_payroll_run(uuid) to authenticated,service_role;
commit;
