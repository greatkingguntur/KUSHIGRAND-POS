-- PR6 salary payment ledger contract tests.
begin;
select plan(13);
select has_table('public','payroll_salary_payments','salary payment ledger exists');
select ok(to_regclass('public.payroll_salary_payment_balances') is not null,'payment balances view exists');
select ok(to_regclass('public.payroll_employee_salary_history') is not null,'employee salary history view exists');
select ok(to_regprocedure('public.record_payroll_salary_payment(uuid,uuid,numeric,text,text,date,text)') is not null,'payment recording RPC exists');
select ok((select relrowsecurity from pg_class where oid='public.payroll_salary_payments'::regclass),'payment RLS enabled');
select ok(exists(select 1 from pg_policies where schemaname='public' and tablename='payroll_salary_payments' and policyname='payroll_salary_payments_read'),'payment read policy exists');
select ok(exists(select 1 from pg_constraint where conrelid='public.payroll_salary_payments'::regclass and contype='c' and pg_get_constraintdef(oid) ilike '%cash%bank%upi%'),'cash bank and UPI methods constrained');
select ok(exists(select 1 from pg_constraint where conrelid='public.payroll_salary_payments'::regclass and contype='c' and pg_get_constraintdef(oid) ilike '%amount%> 0%'),'positive payment amounts enforced');
select ok(exists(select 1 from pg_indexes where schemaname='public' and indexname='payroll_salary_payments_employee_history'),'employee payment history indexed');
select ok(exists(select 1 from pg_indexes where schemaname='public' and indexname='payroll_salary_payments_reference_unique'),'payment reference idempotency enforced');
select ok(pg_get_functiondef('public.record_payroll_salary_payment(uuid,uuid,numeric,text,text,date,text)'::regprocedure) ilike '%Only approved and locked payroll can be paid%','payments require locked payroll');
select ok(pg_get_functiondef('public.record_payroll_salary_payment(uuid,uuid,numeric,text,text,date,text)'::regprocedure) ilike '%Payment exceeds pending salary balance%','overpayment prevented');
select ok(pg_get_viewdef('public.payroll_salary_payment_balances'::regclass,true) ilike '%partially_paid%','partial and full settlement statuses calculated');
select * from finish();
rollback;
