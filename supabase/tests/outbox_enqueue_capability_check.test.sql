begin;
select plan(4);
select ok(exists(select 1 from pg_trigger where tgname='online_order_outbox_require_partner_capability' and not tgisinternal),'outbox inserts are guarded by a capability trigger');
select ok((select prosecdef from pg_proc where oid='public.enforce_online_outbox_partner_capability()'::regprocedure),'capability trigger uses controlled security-definer execution');
select ok(not has_function_privilege('authenticated','public.enforce_online_outbox_partner_capability()','EXECUTE'),'authenticated users cannot invoke the trigger helper directly');
select ok(position('online_channel_capabilities' in pg_get_functiondef('public.enforce_online_outbox_partner_capability()'::regprocedure))>0,'outbox insert validates trusted capability records');
select * from finish();
rollback;
