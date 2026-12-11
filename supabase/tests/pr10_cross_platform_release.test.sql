-- PR10 release gate: tenant isolation, payroll idempotency and trusted sync boundaries.
begin;
select plan(11);

select has_table('public','payroll_calculation_runs','payroll runs exist');
select has_table('public','payroll_calculation_items','payroll calculation items exist');
select has_table('public','sync_operation_receipts','trusted sync receipts exist');

select ok(
  exists(select 1 from pg_constraint
    where conrelid='public.payroll_calculation_runs'::regclass
      and contype='u'
      and pg_get_constraintdef(oid) ilike '%restaurant_id, period_start, period_end%'),
  'a tenant can have only one payroll run for an exact period'
);
select ok(
  exists(select 1 from pg_constraint
    where conrelid='public.payroll_calculation_items'::regclass
      and contype='u'
      and pg_get_constraintdef(oid) ilike '%restaurant_id, payroll_run_id, employee_salary_profile_id%'),
  'an employee can have only one calculation item per tenant payroll run'
);
select ok(
  exists(select 1 from pg_indexes
    where schemaname='public' and tablename='sync_operation_receipts'
      and indexdef ilike 'create unique index%'
      and indexdef ilike '%restaurant_id%device_id%idempotency_key%'),
  'sync retries are deduplicated by tenant, device and idempotency key'
);
select ok(
  (select relrowsecurity from pg_class where oid='public.payroll_calculation_runs'::regclass)
  and (select relrowsecurity from pg_class where oid='public.payroll_calculation_items'::regclass),
  'payroll runs and items enforce row-level security'
);
select ok(
  (select relrowsecurity from pg_class where oid='public.sync_operation_receipts'::regclass)
  and (select relrowsecurity from pg_class where oid='public.cloud_change_events'::regclass),
  'sync receipts and cloud change feed enforce row-level security'
);
select ok(
  has_function_privilege('service_role',
    'public.ingest_sync_operation(uuid,uuid,uuid,text,text,text,text,integer,jsonb)','EXECUTE')
  and not has_function_privilege('authenticated',
    'public.ingest_sync_operation(uuid,uuid,uuid,text,text,text,text,integer,jsonb)','EXECUTE')
  and not has_function_privilege('anon',
    'public.ingest_sync_operation(uuid,uuid,uuid,text,text,text,text,integer,jsonb)','EXECUTE'),
  'only the trusted service role can ingest cloud sync operations'
);
select ok(
  to_regprocedure('public.calculate_payroll_run(uuid,date,date)') is not null
  and to_regprocedure('public.validate_payroll_run(uuid)') is not null
  and to_regprocedure('public.finalize_payroll_run(uuid)') is not null,
  'payroll calculation, validation and finalization entry points exist'
);
select ok(
  exists(select 1 from pg_policies
    where schemaname='public' and tablename='payroll_calculation_runs'
      and qual ilike '%restaurant%')
  and exists(select 1 from pg_policies
    where schemaname='public' and tablename='payroll_calculation_items'
      and qual ilike '%restaurant%'),
  'payroll row policies are tenant-scoped'
);
select ok(
  exists(select 1 from pg_constraint
    where conrelid='public.payroll_calculation_items'::regclass
      and contype='f'
      and pg_get_constraintdef(oid) ilike '%restaurant_id%'
      and pg_get_constraintdef(oid) ilike '%payroll_run_id%'),
  'payroll items reference runs within the same restaurant'
);

select * from finish();
rollback;
