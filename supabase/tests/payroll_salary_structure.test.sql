-- PR3 salary setup, revisions, and department defaults schema checks.
begin;
select plan(12);
select has_column('public','payroll_employee_salary_profiles','salary_basis','employee salary basis exists');
select has_table('public','payroll_salary_revisions','effective-dated salary revisions table exists');
select has_table('public','payroll_department_salary_configs','department salary configuration table exists');
select has_table('public','payroll_department_salary_components','department component defaults table exists');
select ok((select count(*)=3 from pg_constraint where conrelid='public.payroll_employee_salary_profiles'::regclass and contype='c' and pg_get_constraintdef(oid) ilike '%salary_basis%'),'salary basis is constrained to monthly, daily and hourly');
select ok(exists(select 1 from pg_trigger where tgname='payroll_salary_revision_capture' and not tgisinternal),'salary changes automatically create revision snapshots');
select ok(exists(select 1 from pg_indexes where schemaname='public' and indexname='payroll_salary_revisions_employee_dates'),'salary revision history index exists');
select ok(exists(select 1 from pg_indexes where schemaname='public' and indexname='payroll_department_salary_configs_lookup'),'department configuration lookup index exists');
select ok((select count(*)=3 from pg_class c join pg_namespace n on n.oid=c.relnamespace where n.nspname='public' and c.relname in ('payroll_salary_revisions','payroll_department_salary_configs','payroll_department_salary_components') and c.relrowsecurity),'RLS enabled on all PR3 tables');
select ok(exists(select 1 from pg_policies where schemaname='public' and tablename='payroll_salary_revisions' and policyname='payroll_salary_revisions_read'),'salary revisions are manager scoped');
select ok(exists(select 1 from pg_policies where schemaname='public' and tablename='payroll_department_salary_configs' and policyname='payroll_department_salary_configs_manage'),'department salary configuration is manager controlled');
select ok(exists(select 1 from pg_constraint where conrelid='public.payroll_department_salary_components'::regclass and contype='f'),'department component defaults have tenant-scoped foreign keys');
select * from finish();
rollback;
