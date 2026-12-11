-- PR1 payroll schema and security smoke checks.
begin;

select plan(8);

select has_table('public', 'payroll_salary_structures', 'salary structures table exists');
select has_table('public', 'payroll_salary_components', 'salary components table exists');
select has_table('public', 'payroll_employee_salary_profiles', 'employee salary profiles table exists');
select has_table('public', 'payroll_employee_salary_components', 'employee salary component assignments table exists');
select has_table('public', 'payroll_audit_history', 'payroll audit history table exists');

select ok(
  (select count(*) = 5 from pg_class c
   join pg_namespace n on n.oid = c.relnamespace
   where n.nspname = 'public'
     and c.relname in ('payroll_salary_structures','payroll_salary_components',
       'payroll_employee_salary_profiles','payroll_employee_salary_components','payroll_audit_history')
     and c.relrowsecurity),
  'RLS is enabled on every payroll table'
);

select ok(
  to_regprocedure('public.can_manage_payroll(uuid)') is not null,
  'payroll permission helper exists'
);

select ok(
  exists(select 1 from pg_trigger
         where tgname = 'payroll_salary_profiles_audit' and not tgisinternal),
  'salary profile audit trigger exists'
);

select * from finish();
rollback;
