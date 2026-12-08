begin;
select plan(5);
select ok((select prosecdef from pg_proc where oid='public.claim_online_order_outbox(text,integer)'::regprocedure),'outbox claim remains security definer');
select ok(has_function_privilege('service_role','public.claim_online_order_outbox(text,integer)','EXECUTE'),'trusted worker can claim eligible commands');
select ok(not has_function_privilege('authenticated','public.claim_online_order_outbox(text,integer)','EXECUTE'),'browser users cannot claim partner commands');
select ok(not has_function_privilege('anon','public.claim_online_order_outbox(text,integer)','EXECUTE'),'anonymous users cannot claim partner commands');
select ok(position('online_channel_capabilities' in pg_get_functiondef('public.claim_online_order_outbox(text,integer)'::regprocedure))>0,'worker claims are gated by verified outlet capabilities');
select * from finish();
rollback;
