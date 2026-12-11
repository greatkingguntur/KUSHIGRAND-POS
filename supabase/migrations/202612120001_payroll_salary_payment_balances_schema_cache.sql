-- Repair the payroll payment balance API view and refresh PostgREST's schema cache.
-- The source tables and payment ledger were introduced by PR6; this migration
-- reasserts the public view so existing production databases expose it consistently.
begin;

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

grant select on public.payroll_salary_payment_balances to authenticated,service_role;
notify pgrst, 'reload schema';

commit;
