begin;
select plan(10);
select has_table('public','online_settlement_batches','settlement batches exist');
select has_table('public','online_settlement_lines','settlement lines exist');
select ok((select relrowsecurity from pg_class where oid='public.online_settlement_lines'::regclass),'settlement lines enforce RLS');
select ok(has_function_privilege('service_role','public.ingest_online_settlement(uuid,uuid,text,text,timestamptz,timestamptz,jsonb)','EXECUTE'),'trusted adapter can ingest normalized settlement batches');
select ok(not has_function_privilege('authenticated','public.ingest_online_settlement(uuid,uuid,text,text,timestamptz,timestamptz,jsonb)','EXECUTE'),'browser users cannot ingest settlement batches');
select ok(not has_function_privilege('anon','public.ingest_online_settlement(uuid,uuid,text,text,timestamptz,timestamptz,jsonb)','EXECUTE'),'anonymous users cannot ingest settlement batches');
select ok(exists(select 1 from pg_indexes where schemaname='public' and tablename='online_settlement_batches' and indexdef ilike '%unique% (restaurant_id, channel, external_settlement_id)%'),'settlement batches have idempotent external identifiers');
select ok(exists(select 1 from pg_indexes where schemaname='public' and tablename='online_settlement_lines' and indexdef ilike '%unique% (restaurant_id, batch_id, external_line_id)%'),'external line identifiers are unique within a settlement batch');
select ok(exists(select 1 from pg_indexes where schemaname='public' and indexname='online_settlement_lines_order_idx'),'settlement lines can be reconciled by restaurant order');
select ok(exists(select 1 from information_schema.columns where table_schema='public' and table_name='online_settlement_lines' and column_name='order_amount_comparable'),
  'amount comparisons require explicit partner semantic confirmation');
select * from finish();
rollback;
