-- PR6: salary disbursement ledger, partial/full settlement and employee payment history.
begin;

-- A composite key guarantees that a payment item belongs to the selected run and employee.
create unique index if not exists payroll_calculation_items_payment_scope
 on public.payroll_calculation_items(restaurant_id,id,payroll_run_id,employee_salary_profile_id);

create table if not exists public.payroll_salary_payments (
 id uuid primary key default gen_random_uuid(),
 restaurant_id uuid not null,
 payroll_run_id uuid not null,
 payroll_item_id uuid not null,
 employee_salary_profile_id uuid not null,
 amount numeric(14,2) not null check(amount>0),
 currency_code text not null check(currency_code ~ '^[A-Z]{3}$'),
 payment_method text not null check(payment_method in ('cash','bank','upi')),
 payment_reference text,
 paid_on date not null default current_date,
 notes text not null default '',
 recorded_by uuid references auth.users(id) on delete set null,
 created_at timestamptz not null default now(),
 foreign key(restaurant_id,payroll_run_id)
  references public.payroll_calculation_runs(restaurant_id,id) on delete restrict,
 foreign key(restaurant_id,payroll_item_id,payroll_run_id,employee_salary_profile_id)
  references public.payroll_calculation_items(restaurant_id,id,payroll_run_id,employee_salary_profile_id) on delete restrict,
 foreign key(restaurant_id,employee_salary_profile_id)
  references public.payroll_employee_salary_profiles(restaurant_id,id) on delete restrict,
 unique(restaurant_id,id),
 check(payment_reference is null or length(trim(payment_reference)) between 1 and 160)
);
create unique index if not exists payroll_salary_payments_reference_unique
 on public.payroll_salary_payments(restaurant_id,payment_method,payment_reference)
 where payment_reference is not null;
create index if not exists payroll_salary_payments_employee_history
 on public.payroll_salary_payments(restaurant_id,employee_salary_profile_id,paid_on desc);
create index if not exists payroll_salary_payments_run
 on public.payroll_salary_payments(restaurant_id,payroll_run_id,paid_on desc);

create or replace view public.payroll_salary_payment_balances
with (security_invoker=true) as
 select i.restaurant_id,i.payroll_run_id,i.id as payroll_item_id,
  i.employee_salary_profile_id,p.employee_code,p.employee_name,p.email,p.phone,
  r.period_start,r.period_end,r.status as payroll_status,
  coalesce(w.workflow_status,'draft') as workflow_status,
  i.currency_code,i.gross_pay,i.total_deductions,i.net_pay,
  coalesce(sum(sp.amount),0)::numeric(14,2) as paid_amount,
  greatest(0,i.net_pay-coalesce(sum(sp.amount),0))::numeric(14,2) as pending_amount,
  case when coalesce(sum(sp.amount),0)>=i.net_pay then 'paid'
       when coalesce(sum(sp.amount),0)>0 then 'partially_paid'
       else 'pending' end as payment_status
 from public.payroll_calculation_items i
 join public.payroll_employee_salary_profiles p
  on p.restaurant_id=i.restaurant_id and p.id=i.employee_salary_profile_id
 join public.payroll_calculation_runs r
  on r.restaurant_id=i.restaurant_id and r.id=i.payroll_run_id
 left join public.payroll_processing_workflows w
  on w.restaurant_id=i.restaurant_id and w.payroll_run_id=i.payroll_run_id
 left join public.payroll_salary_payments sp
  on sp.restaurant_id=i.restaurant_id and sp.payroll_item_id=i.id
 group by i.restaurant_id,i.payroll_run_id,i.id,i.employee_salary_profile_id,
  p.employee_code,p.employee_name,p.email,p.phone,r.period_start,r.period_end,
  r.status,w.workflow_status,i.currency_code,i.gross_pay,i.total_deductions,i.net_pay;

create or replace view public.payroll_employee_salary_history
with (security_invoker=true) as
 select b.restaurant_id,b.employee_salary_profile_id,b.employee_code,b.employee_name,
  b.payroll_run_id,b.payroll_item_id,b.period_start,b.period_end,b.currency_code,
  b.gross_pay,b.total_deductions,b.net_pay,b.paid_amount,b.pending_amount,b.payment_status,
  sp.id as payment_id,sp.amount as payment_amount,sp.payment_method,
  sp.payment_reference,sp.paid_on,sp.notes,sp.created_at as payment_created_at
 from public.payroll_salary_payment_balances b
 left join public.payroll_salary_payments sp
  on sp.restaurant_id=b.restaurant_id and sp.payroll_item_id=b.payroll_item_id;

create or replace function public.record_payroll_salary_payment(
 p_payroll_run_id uuid,
 p_employee_salary_profile_id uuid,
 p_amount numeric,
 p_payment_method text,
 p_payment_reference text default null,
 p_paid_on date default current_date,
 p_notes text default ''
) returns uuid
language plpgsql security definer set search_path='' as $$
declare
 v_run public.payroll_calculation_runs%rowtype;
 v_item public.payroll_calculation_items%rowtype;
 v_workflow text;
 v_paid numeric(14,2);
 v_payment_id uuid;
begin
 if p_amount is null or p_amount<=0 then raise exception 'Payment amount must be greater than zero'; end if;
 if p_payment_method not in ('cash','bank','upi') then raise exception 'Payment method must be cash, bank or UPI'; end if;
 select * into v_run from public.payroll_calculation_runs
  where id=p_payroll_run_id for update;
 if not found or not public.can_manage_payroll(v_run.restaurant_id) then
  raise exception 'Payroll manager access required' using errcode='42501';
 end if;
 select workflow_status into v_workflow from public.payroll_processing_workflows
  where restaurant_id=v_run.restaurant_id and payroll_run_id=v_run.id for update;
 if v_workflow<>'locked' then raise exception 'Only approved and locked payroll can be paid'; end if;
 select * into v_item from public.payroll_calculation_items
  where restaurant_id=v_run.restaurant_id and payroll_run_id=v_run.id
   and employee_salary_profile_id=p_employee_salary_profile_id for update;
 if not found then raise exception 'Employee payroll line not found in this run'; end if;
 if p_payment_reference is not null and length(trim(p_payment_reference))=0 then
  raise exception 'Payment reference cannot be blank'; end if;
 select coalesce(sum(amount),0) into v_paid from public.payroll_salary_payments
  where restaurant_id=v_run.restaurant_id and payroll_item_id=v_item.id;
 if p_amount>v_item.net_pay-v_paid then raise exception 'Payment exceeds pending salary balance'; end if;
 insert into public.payroll_salary_payments(
  restaurant_id,payroll_run_id,payroll_item_id,employee_salary_profile_id,
  amount,currency_code,payment_method,payment_reference,paid_on,notes,recorded_by
 ) values (
  v_run.restaurant_id,v_run.id,v_item.id,p_employee_salary_profile_id,
  round(p_amount,2),v_item.currency_code,p_payment_method,
  nullif(trim(p_payment_reference),''),coalesce(p_paid_on,current_date),
  coalesce(p_notes,''),auth.uid()
 ) returning id into v_payment_id;
 insert into public.payroll_audit_history(
  restaurant_id,actor_user_id,action,entity_type,entity_id,new_values
 ) values (
  v_run.restaurant_id,auth.uid(),'salary_payment_recorded','payroll_salary_payments',
  v_payment_id,jsonb_build_object('payroll_run_id',v_run.id,
   'employee_salary_profile_id',p_employee_salary_profile_id,
   'amount',round(p_amount,2),'payment_method',p_payment_method,
   'payment_reference',nullif(trim(p_payment_reference),''),'paid_on',p_paid_on)
 );
 return v_payment_id;
end $$;

alter table public.payroll_salary_payments enable row level security;
create policy payroll_salary_payments_read on public.payroll_salary_payments
 for select to authenticated using(public.can_manage_payroll(restaurant_id));
revoke all on public.payroll_salary_payments from anon,authenticated;
grant select on public.payroll_salary_payments to authenticated;
grant all on public.payroll_salary_payments to service_role;
grant select on public.payroll_salary_payment_balances,public.payroll_employee_salary_history to authenticated,service_role;
revoke all on function public.record_payroll_salary_payment(uuid,uuid,numeric,text,text,date,text) from public,anon,authenticated;
grant execute on function public.record_payroll_salary_payment(uuid,uuid,numeric,text,text,date,text) to authenticated,service_role;

commit;
