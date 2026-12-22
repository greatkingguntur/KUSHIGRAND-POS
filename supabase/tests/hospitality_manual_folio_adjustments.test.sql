begin;
create extension if not exists pgtap with schema extensions;
select plan(5);
select has_function('public','adjust_hospitality_guest_folio',array['uuid','uuid','text','bigint','text','uuid'],
 'Manual folio adjustment RPC exists');
select ok(exists(select 1 from pg_constraint where conrelid='public.hospitality_folio_adjustments'::regclass
 and conname='hospitality_folio_adjustments_adjustment_type_check'
 and pg_get_constraintdef(oid) like '%manual_debit%'
 and pg_get_constraintdef(oid) like '%manual_credit%'),
 'Adjustment ledger supports audited manual debits and credits');
select ok(has_function_privilege('authenticated',
 'public.adjust_hospitality_guest_folio(uuid,uuid,text,bigint,text,uuid)','execute'),
 'Authenticated callers use the role-checked adjustment RPC');
select ok(not has_function_privilege('anon',
 'public.adjust_hospitality_guest_folio(uuid,uuid,text,bigint,text,uuid)','execute'),
 'Anonymous callers cannot post adjustments');
select ok((select relrowsecurity from pg_class where oid='public.hospitality_folio_adjustments'::regclass),
 'Adjustment ledger remains protected by RLS');
select * from finish();
rollback;
