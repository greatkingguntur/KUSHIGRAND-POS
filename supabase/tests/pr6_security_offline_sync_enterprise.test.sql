-- PR6 security, audit, offline sync and enterprise schema regression tests.
begin;
select plan(20);

select has_table('public','billing_role_permissions','role permission matrix exists');
select has_table('public','billing_approval_requests','approval workflow exists');
select has_table('public','billing_financial_change_history','financial before/after history exists');
select has_table('public','pos_offline_sync_batches','offline sync batch queue exists');
select has_table('public','pos_offline_sync_conflicts','offline conflict recovery exists');
select has_table('public','pos_device_sync_cursors','per-device sync cursors exist');
select has_table('public','pos_device_printers','device printer registry exists');
select has_table('public','platform_backup_recovery_events','backup recovery evidence exists');

select has_function('public','has_billing_permission',array['uuid','text']);
select has_function('public','set_billing_role_permission',array['uuid','text','text','boolean']);
select has_function('public','decide_billing_approval',array['uuid','boolean','text']);
select has_function('public','capture_billing_financial_change',array[]::text[]);

select ok(
 (select relrowsecurity from pg_class where oid='public.pos_offline_sync_batches'::regclass),
 'offline sync batches have RLS enabled'
);
select ok(
 (select relrowsecurity from pg_class where oid='public.billing_approval_requests'::regclass),
 'approval requests have RLS enabled'
);
select ok(
 not has_table_privilege('authenticated','public.billing_financial_change_history','INSERT'),
 'authenticated clients cannot insert financial history'
);
select ok(
 not has_table_privilege('authenticated','public.billing_financial_change_history','UPDATE'),
 'authenticated clients cannot rewrite financial history'
);
select ok(
 not has_function_privilege('anon','public.set_billing_role_permission(uuid,text,text,boolean)','EXECUTE'),
 'anonymous users cannot modify role permissions'
);
select ok(
 has_function_privilege('authenticated','public.has_billing_permission(uuid,text)','EXECUTE'),
 'authenticated clients can evaluate permission checks'
);
select ok(
 exists(select 1 from pg_constraint where conrelid='public.pos_offline_sync_batches'::regclass and contype='u'),
 'offline batch idempotency uniqueness is enforced'
);
select ok(
 exists(select 1 from pg_trigger where tgname='billing_invoices_financial_history' and not tgisinternal),
 'invoice financial changes are captured'
);

select * from finish();
rollback;
