-- PR1 payroll schema and security smoke checks.
begin;
do $$
declare v_table text;
begin
 foreach v_table in array array['payroll_salary_structures','payroll_salary_components',
 'payroll_employee_salary_profiles','payroll_employee_salary_components','payroll_audit_history'] loop
  if to_regclass('public.'||v_table) is null then raise exception 'Missing payroll table: %',v_table; end if;
  if not exists(select 1 from pg_class c join pg_namespace n on n.oid=c.relnamespace
    where n.nspname='public' and c.relname=v_table and c.relrowsecurity) then
    raise exception 'RLS is not enabled on %',v_table;
  end if;
 end loop;
 if to_regprocedure('public.can_manage_payroll(uuid)') is null then raise exception 'Missing payroll permission helper'; end if;
 if not exists(select 1 from pg_trigger where tgname='payroll_salary_profiles_audit' and not tgisinternal) then
  raise exception 'Missing salary profile audit trigger';
 end if;
end $$;
rollback;
