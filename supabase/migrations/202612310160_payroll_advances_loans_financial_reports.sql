-- PR7: employee advances, loans, repayment schedules, bonuses/incentives and payroll finance reports.
begin;
create table if not exists public.payroll_employee_advances (
 id uuid primary key default gen_random_uuid(), restaurant_id uuid not null, employee_salary_profile_id uuid not null,
 advance_number text not null, principal_amount numeric(14,2) not null check(principal_amount>0),
 currency_code text not null default 'INR' check(currency_code ~ '^[A-Z]{3}$'), issued_on date not null default current_date,
 purpose text not null default '', status text not null default 'active' check(status in ('active','settled','cancelled')),
 approved_by uuid references auth.users(id) on delete set null, approved_at timestamptz,
 created_by uuid not null default auth.uid() references auth.users(id) on delete restrict, created_at timestamptz not null default now(),
 unique(restaurant_id,id), unique(restaurant_id,advance_number),
 foreign key(restaurant_id,employee_salary_profile_id) references public.payroll_employee_salary_profiles(restaurant_id,id) on delete restrict,
 check((status='active' and approved_at is not null) or status in ('settled','cancelled'))
);
create table if not exists public.payroll_employee_loans (
 id uuid primary key default gen_random_uuid(), restaurant_id uuid not null, employee_salary_profile_id uuid not null,
 loan_number text not null, principal_amount numeric(14,2) not null check(principal_amount>0),
 annual_interest_rate numeric(7,4) not null default 0 check(annual_interest_rate between 0 and 100),
 term_months integer not null check(term_months between 1 and 600), currency_code text not null default 'INR' check(currency_code ~ '^[A-Z]{3}$'),
 issued_on date not null default current_date, first_due_on date not null, purpose text not null default '',
 status text not null default 'active' check(status in ('active','settled','cancelled')),
 approved_by uuid references auth.users(id) on delete set null, approved_at timestamptz,
 created_by uuid not null default auth.uid() references auth.users(id) on delete restrict, created_at timestamptz not null default now(),
 unique(restaurant_id,id), unique(restaurant_id,loan_number),
 foreign key(restaurant_id,employee_salary_profile_id) references public.payroll_employee_salary_profiles(restaurant_id,id) on delete restrict,
 check(first_due_on>=issued_on), check((status='active' and approved_at is not null) or status in ('settled','cancelled'))
);
create table if not exists public.payroll_finance_repayment_schedules (
 id uuid primary key default gen_random_uuid(), restaurant_id uuid not null, employee_salary_profile_id uuid not null,
 advance_id uuid, loan_id uuid, installment_number integer not null check(installment_number>0), due_on date not null,
 principal_due numeric(14,2) not null check(principal_due>=0), interest_due numeric(14,2) not null default 0 check(interest_due>=0),
 total_due numeric(14,2) generated always as (principal_due+interest_due) stored,
 status text not null default 'scheduled' check(status in ('scheduled','partially_paid','paid','cancelled')),
 created_at timestamptz not null default now(), unique(restaurant_id,id),
 foreign key(restaurant_id,employee_salary_profile_id) references public.payroll_employee_salary_profiles(restaurant_id,id) on delete restrict,
 foreign key(restaurant_id,advance_id) references public.payroll_employee_advances(restaurant_id,id) on delete restrict,
 foreign key(restaurant_id,loan_id) references public.payroll_employee_loans(restaurant_id,id) on delete restrict,
 check(num_nonnulls(advance_id,loan_id)=1), unique(restaurant_id,advance_id,installment_number), unique(restaurant_id,loan_id,installment_number)
);
create table if not exists public.payroll_finance_repayments (
 id uuid primary key default gen_random_uuid(), restaurant_id uuid not null, schedule_id uuid not null,
 employee_salary_profile_id uuid not null, amount numeric(14,2) not null check(amount>0), paid_on date not null default current_date,
 payment_method text not null check(payment_method in ('cash','bank','upi','payroll_deduction')), payment_reference text,
 notes text not null default '', recorded_by uuid references auth.users(id) on delete set null, created_at timestamptz not null default now(),
 foreign key(restaurant_id,schedule_id) references public.payroll_finance_repayment_schedules(restaurant_id,id) on delete restrict,
 foreign key(restaurant_id,employee_salary_profile_id) references public.payroll_employee_salary_profiles(restaurant_id,id) on delete restrict,
 check(payment_reference is null or length(trim(payment_reference)) between 1 and 160), unique(restaurant_id,id)
);
create index if not exists payroll_finance_schedule_due on public.payroll_finance_repayment_schedules(restaurant_id,status,due_on);
create index if not exists payroll_finance_repayments_schedule on public.payroll_finance_repayments(restaurant_id,schedule_id,paid_on);
create unique index if not exists payroll_finance_repayments_reference_unique on public.payroll_finance_repayments(restaurant_id,payment_method,payment_reference) where payment_reference is not null;

create or replace view public.payroll_finance_repayment_balances with (security_invoker=true) as
 select s.restaurant_id,s.id schedule_id,s.employee_salary_profile_id,s.advance_id,s.loan_id,s.installment_number,s.due_on,
 s.principal_due,s.interest_due,s.total_due,coalesce(sum(r.amount),0)::numeric(14,2) paid_amount,
 greatest(0,s.total_due-coalesce(sum(r.amount),0))::numeric(14,2) pending_amount,
 case when coalesce(sum(r.amount),0)>=s.total_due then 'paid' when coalesce(sum(r.amount),0)>0 then 'partially_paid' else s.status end repayment_status
 from public.payroll_finance_repayment_schedules s left join public.payroll_finance_repayments r
 on r.restaurant_id=s.restaurant_id and r.schedule_id=s.id
 group by s.restaurant_id,s.id,s.employee_salary_profile_id,s.advance_id,s.loan_id,s.installment_number,s.due_on,s.principal_due,s.interest_due,s.total_due,s.status;

create or replace view public.payroll_employee_finance_balances with (security_invoker=true) as
 select a.restaurant_id,a.employee_salary_profile_id,a.id finance_id,'advance'::text finance_type,a.advance_number reference_number,
 a.issued_on,a.currency_code,a.principal_amount original_amount,coalesce(sum(b.paid_amount),0)::numeric(14,2) repaid_amount,
 greatest(0,a.principal_amount-coalesce(sum(b.paid_amount),0))::numeric(14,2) outstanding_amount,a.status
 from public.payroll_employee_advances a left join public.payroll_finance_repayment_balances b
 on b.restaurant_id=a.restaurant_id and b.advance_id=a.id
 group by a.restaurant_id,a.employee_salary_profile_id,a.id,a.advance_number,a.issued_on,a.currency_code,a.principal_amount,a.status
 union all
 select l.restaurant_id,l.employee_salary_profile_id,l.id,'loan',l.loan_number,l.issued_on,l.currency_code,l.principal_amount,
 coalesce(sum(b.paid_amount),0)::numeric(14,2),greatest(0,l.principal_amount-coalesce(sum(b.paid_amount),0))::numeric(14,2),l.status
 from public.payroll_employee_loans l left join public.payroll_finance_repayment_balances b
 on b.restaurant_id=l.restaurant_id and b.loan_id=l.id
 group by l.restaurant_id,l.employee_salary_profile_id,l.id,l.loan_number,l.issued_on,l.currency_code,l.principal_amount,l.status;

create or replace function public.create_payroll_employee_advance(p_employee_salary_profile_id uuid,p_advance_number text,p_amount numeric,
 p_installments integer,p_first_due_on date,p_issued_on date default current_date,p_purpose text default '')
 returns uuid language plpgsql security definer set search_path='' as $$
declare v_restaurant uuid; v_currency text; v_id uuid; v_part numeric(14,2); v_n integer;
begin
 select restaurant_id,currency_code into v_restaurant,v_currency from public.payroll_employee_salary_profiles where id=p_employee_salary_profile_id;
 if not found or not public.can_manage_payroll(v_restaurant) then raise exception 'Payroll manager access required' using errcode='42501'; end if;
 if p_amount is null or p_amount<=0 or p_installments not between 1 and 120 or length(trim(coalesce(p_advance_number,''))) not between 1 and 60
 or p_first_due_on<coalesce(p_issued_on,current_date) then raise exception 'Invalid advance terms'; end if;
 insert into public.payroll_employee_advances(restaurant_id,employee_salary_profile_id,advance_number,principal_amount,currency_code,issued_on,purpose,approved_by,approved_at)
 values(v_restaurant,p_employee_salary_profile_id,trim(p_advance_number),round(p_amount,2),v_currency,coalesce(p_issued_on,current_date),coalesce(p_purpose,''),auth.uid(),now()) returning id into v_id;
 v_part:=round(p_amount/p_installments,2);
 for v_n in 1..p_installments loop
  insert into public.payroll_finance_repayment_schedules(restaurant_id,employee_salary_profile_id,advance_id,installment_number,due_on,principal_due)
  values(v_restaurant,p_employee_salary_profile_id,v_id,v_n,(p_first_due_on+((v_n-1)||' months')::interval)::date,
   case when v_n=p_installments then p_amount-v_part*(p_installments-1) else v_part end);
 end loop; return v_id;
end $$;

create or replace function public.create_payroll_employee_loan(p_employee_salary_profile_id uuid,p_loan_number text,p_principal numeric,
 p_annual_interest_rate numeric,p_term_months integer,p_first_due_on date,p_issued_on date default current_date,p_purpose text default '')
 returns uuid language plpgsql security definer set search_path='' as $$
declare v_restaurant uuid; v_currency text; v_id uuid; v_principal numeric(14,2); v_interest numeric(14,2); v_total_interest numeric(14,2); v_n integer;
begin
 select restaurant_id,currency_code into v_restaurant,v_currency from public.payroll_employee_salary_profiles where id=p_employee_salary_profile_id;
 if not found or not public.can_manage_payroll(v_restaurant) then raise exception 'Payroll manager access required' using errcode='42501'; end if;
 if p_principal is null or p_principal<=0 or p_annual_interest_rate not between 0 and 100 or p_term_months not between 1 and 600
 or length(trim(coalesce(p_loan_number,''))) not between 1 and 60 or p_first_due_on<coalesce(p_issued_on,current_date)
 then raise exception 'Invalid loan terms'; end if;
 insert into public.payroll_employee_loans(restaurant_id,employee_salary_profile_id,loan_number,principal_amount,annual_interest_rate,term_months,currency_code,issued_on,first_due_on,purpose,approved_by,approved_at)
 values(v_restaurant,p_employee_salary_profile_id,trim(p_loan_number),round(p_principal,2),p_annual_interest_rate,p_term_months,v_currency,
 coalesce(p_issued_on,current_date),p_first_due_on,coalesce(p_purpose,''),auth.uid(),now()) returning id into v_id;
 v_principal:=round(p_principal/p_term_months,2);
 v_total_interest:=round(p_principal*p_annual_interest_rate/100*(p_term_months/12.0),2); v_interest:=round(v_total_interest/p_term_months,2);
 for v_n in 1..p_term_months loop
  insert into public.payroll_finance_repayment_schedules(restaurant_id,employee_salary_profile_id,loan_id,installment_number,due_on,principal_due,interest_due)
  values(v_restaurant,p_employee_salary_profile_id,v_id,v_n,(p_first_due_on+((v_n-1)||' months')::interval)::date,
   case when v_n=p_term_months then p_principal-v_principal*(p_term_months-1) else v_principal end,
   case when v_n=p_term_months then v_total_interest-v_interest*(p_term_months-1) else v_interest end);
 end loop; return v_id;
end $$;

create or replace function public.record_payroll_finance_repayment(p_schedule_id uuid,p_amount numeric,p_payment_method text,
 p_paid_on date default current_date,p_payment_reference text default null,p_notes text default '')
 returns uuid language plpgsql security definer set search_path='' as $$
declare v public.payroll_finance_repayment_schedules%rowtype; v_paid numeric(14,2); v_id uuid;
begin
 select * into v from public.payroll_finance_repayment_schedules where id=p_schedule_id for update;
 if not found or not public.can_manage_payroll(v.restaurant_id) then raise exception 'Payroll manager access required' using errcode='42501'; end if;
 if p_amount is null or p_amount<=0 or p_payment_method not in ('cash','bank','upi','payroll_deduction') then raise exception 'Invalid repayment details'; end if;
 select coalesce(sum(amount),0) into v_paid from public.payroll_finance_repayments where restaurant_id=v.restaurant_id and schedule_id=v.id;
 if round(p_amount,2)>v.total_due-v_paid then raise exception 'Repayment exceeds outstanding installment'; end if;
 insert into public.payroll_finance_repayments(restaurant_id,schedule_id,employee_salary_profile_id,amount,paid_on,payment_method,payment_reference,notes,recorded_by)
 values(v.restaurant_id,v.id,v.employee_salary_profile_id,round(p_amount,2),coalesce(p_paid_on,current_date),p_payment_method,nullif(trim(p_payment_reference),''),coalesce(p_notes,''),auth.uid())
 returning id into v_id;
 update public.payroll_finance_repayment_schedules set status=case when v_paid+round(p_amount,2)>=v.total_due then 'paid' else 'partially_paid' end where id=v.id;
 return v_id;
end $$;

create or replace function public.record_payroll_bonus_incentive(p_employee_salary_profile_id uuid,p_adjustment_type text,p_amount numeric,
 p_apply_period_start date,p_description text default '') returns uuid language plpgsql security definer set search_path='' as $$
declare v_restaurant uuid; v_currency text; v_id uuid;
begin
 select restaurant_id,currency_code into v_restaurant,v_currency from public.payroll_employee_salary_profiles where id=p_employee_salary_profile_id;
 if not found or not public.can_manage_payroll(v_restaurant) then raise exception 'Payroll manager access required' using errcode='42501'; end if;
 if p_adjustment_type not in ('bonus','incentive') or p_amount is null or p_amount<=0 or p_apply_period_start is null then raise exception 'Invalid bonus/incentive details'; end if;
 insert into public.payroll_employee_payroll_adjustments(restaurant_id,employee_salary_profile_id,adjustment_type,direction,amount,currency_code,apply_period_start,description,status)
 values(v_restaurant,p_employee_salary_profile_id,p_adjustment_type,'earning',round(p_amount,2),v_currency,p_apply_period_start,coalesce(p_description,''),'pending')
 returning id into v_id; return v_id;
end $$;

create or replace view public.payroll_expenditure_report with (security_invoker=true) as
 select b.restaurant_id,b.payroll_run_id,b.period_start,b.period_end,p.department,p.designation,b.currency_code,
 count(*)::integer employee_count,sum(b.gross_pay)::numeric(16,2) gross_pay,sum(b.total_deductions)::numeric(16,2) total_deductions,
 sum(b.net_pay)::numeric(16,2) net_pay,sum(b.paid_amount)::numeric(16,2) paid_amount,sum(b.pending_amount)::numeric(16,2) pending_amount
 from public.payroll_salary_payment_balances b join public.payroll_employee_salary_profiles p
 on p.restaurant_id=b.restaurant_id and p.id=b.employee_salary_profile_id
 group by b.restaurant_id,b.payroll_run_id,b.period_start,b.period_end,p.department,p.designation,b.currency_code;
create or replace view public.payroll_department_salary_report with (security_invoker=true) as
 select restaurant_id,payroll_run_id,period_start,period_end,coalesce(department,'Unassigned') department,currency_code,
 sum(employee_count)::integer employee_count,sum(gross_pay)::numeric(16,2) gross_pay,sum(total_deductions)::numeric(16,2) total_deductions,
 sum(net_pay)::numeric(16,2) net_pay,sum(paid_amount)::numeric(16,2) paid_amount,sum(pending_amount)::numeric(16,2) pending_amount
 from public.payroll_expenditure_report group by restaurant_id,payroll_run_id,period_start,period_end,coalesce(department,'Unassigned'),currency_code;
create or replace view public.payroll_payment_status_report with (security_invoker=true) as
 select restaurant_id,payroll_run_id,period_start,period_end,currency_code,payment_status,count(*)::integer employee_count,
 sum(net_pay)::numeric(16,2) net_pay,sum(paid_amount)::numeric(16,2) paid_amount,sum(pending_amount)::numeric(16,2) pending_amount
 from public.payroll_salary_payment_balances group by restaurant_id,payroll_run_id,period_start,period_end,currency_code,payment_status;
create or replace view public.payroll_monthly_annual_summary with (security_invoker=true) as
 select restaurant_id,date_trunc('month',period_start)::date month_start,date_trunc('year',period_start)::date year_start,currency_code,
 count(distinct payroll_run_id)::integer payroll_runs,sum(employee_count)::integer employee_period_count,
 sum(gross_pay)::numeric(16,2) gross_pay,sum(total_deductions)::numeric(16,2) total_deductions,
 sum(net_pay)::numeric(16,2) net_pay,sum(paid_amount)::numeric(16,2) paid_amount,sum(pending_amount)::numeric(16,2) pending_amount
 from public.payroll_expenditure_report group by restaurant_id,date_trunc('month',period_start),date_trunc('year',period_start),currency_code;

alter table public.payroll_employee_advances enable row level security;
alter table public.payroll_employee_loans enable row level security;
alter table public.payroll_finance_repayment_schedules enable row level security;
alter table public.payroll_finance_repayments enable row level security;
create policy payroll_advances_read on public.payroll_employee_advances for select to authenticated using(public.can_manage_payroll(restaurant_id));
create policy payroll_loans_read on public.payroll_employee_loans for select to authenticated using(public.can_manage_payroll(restaurant_id));
create policy payroll_finance_schedule_read on public.payroll_finance_repayment_schedules for select to authenticated using(public.can_manage_payroll(restaurant_id));
create policy payroll_finance_repayments_read on public.payroll_finance_repayments for select to authenticated using(public.can_manage_payroll(restaurant_id));
revoke all on public.payroll_employee_advances,public.payroll_employee_loans,public.payroll_finance_repayment_schedules,public.payroll_finance_repayments from anon,authenticated;
grant select on public.payroll_employee_advances,public.payroll_employee_loans,public.payroll_finance_repayment_schedules,public.payroll_finance_repayments to authenticated;
grant all on public.payroll_employee_advances,public.payroll_employee_loans,public.payroll_finance_repayment_schedules,public.payroll_finance_repayments to service_role;
grant select on public.payroll_finance_repayment_balances,public.payroll_employee_finance_balances,public.payroll_expenditure_report,
 public.payroll_department_salary_report,public.payroll_payment_status_report,public.payroll_monthly_annual_summary to authenticated,service_role;
revoke all on function public.create_payroll_employee_advance(uuid,text,numeric,integer,date,date,text) from public,anon,authenticated;
revoke all on function public.create_payroll_employee_loan(uuid,text,numeric,numeric,integer,date,date,text) from public,anon,authenticated;
revoke all on function public.record_payroll_finance_repayment(uuid,numeric,text,date,text,text) from public,anon,authenticated;
revoke all on function public.record_payroll_bonus_incentive(uuid,text,numeric,date,text) from public,anon,authenticated;
grant execute on function public.create_payroll_employee_advance(uuid,text,numeric,integer,date,date,text) to authenticated,service_role;
grant execute on function public.create_payroll_employee_loan(uuid,text,numeric,numeric,integer,date,date,text) to authenticated,service_role;
grant execute on function public.record_payroll_finance_repayment(uuid,numeric,text,date,text,text) to authenticated,service_role;
grant execute on function public.record_payroll_bonus_incentive(uuid,text,numeric,date,text) to authenticated,service_role;
commit;
