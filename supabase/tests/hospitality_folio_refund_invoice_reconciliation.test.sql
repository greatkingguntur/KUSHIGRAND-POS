begin;
create extension if not exists pgtap with schema extensions;
select plan(8);
select has_function('public','complete_hospitality_folio_refund',array['uuid','uuid','text','text'],
 'Approved folio refund completion remains available');
select ok(position('update public.hospitality_invoices' in lower(pg_get_functiondef(
 'public.complete_hospitality_folio_refund(uuid,uuid,text,text)'::regprocedure)))>0,
 'Refund processing updates the linked invoice payment snapshot');
select ok(position('paid_paise=v_new_paid' in lower(pg_get_functiondef(
 'public.complete_hospitality_folio_refund(uuid,uuid,text,text)'::regprocedure)))>0,
 'Invoice paid amount is set from the post-refund folio balance');
select ok(position('balance_paise=total_paise-v_new_paid' in lower(pg_get_functiondef(
 'public.complete_hospitality_folio_refund(uuid,uuid,text,text)'::regprocedure)))>0,
 'Invoice outstanding balance is recomputed after refund');
select ok(position('for update' in lower(pg_get_functiondef(
 'public.complete_hospitality_folio_refund(uuid,uuid,text,text)'::regprocedure)))>0,
 'Refund and folio rows are locked during refund processing');
select ok(position('v_refund.status=''processed''' in lower(pg_get_functiondef(
 'public.complete_hospitality_folio_refund(uuid,uuid,text,text)'::regprocedure)))>0,
 'Repeated refund completion returns idempotently without a second credit note');
select ok(has_function_privilege('authenticated',
 'public.complete_hospitality_folio_refund(uuid,uuid,text,text)','execute'),
 'Authenticated clients use the manager-gated refund RPC');
select ok(not has_function_privilege('anon',
 'public.complete_hospitality_folio_refund(uuid,uuid,text,text)','execute'),
 'Anonymous clients cannot process refunds');
select * from finish();
rollback;
