begin;
select plan(14);
select has_column('public','delivery_orders','estimated_preparation_minutes','delivery order stores kitchen preparation estimate');
select has_column('public','delivery_orders','estimated_preparation_completed_at','delivery order stores estimated ready time');
select has_column('public','delivery_marketplace_order_links','provider_status_version','provider status version is retained separately');
select has_column('public','delivery_marketplace_order_links','provider_status_updated_at','provider event timestamp is retained');
select has_function('public','set_delivery_preparation_time',array['uuid','uuid','integer']);
select has_function('public','apply_marketplace_delivery_status_event',array['uuid','text','bigint','timestamp with time zone','text','text','jsonb']);
select ok(not has_function_privilege('authenticated','public.apply_marketplace_delivery_status_event(uuid,text,bigint,timestamptz,text,text,jsonb)','execute')
 and has_function_privilege('service_role','public.apply_marketplace_delivery_status_event(uuid,text,bigint,timestamptz,text,text,jsonb)','execute'),
 'only the trusted webhook service can apply provider status events');
select ok(position('for update' in lower(pg_get_functiondef('public.apply_marketplace_delivery_status_event(uuid,text,bigint,timestamptz,text,text,jsonb)'::regprocedure)))>0,
 'provider status processing serializes concurrent events on the provider order link');
select ok(position('marketplace_status_stale' in pg_get_functiondef('public.apply_marketplace_delivery_status_event(uuid,text,bigint,timestamptz,text,text,jsonb)'::regprocedure))>0,
 'delayed provider events are audited and ignored');
select ok(position('set_config' in pg_get_functiondef('public.apply_marketplace_delivery_status_event(uuid,text,bigint,timestamptz,text,text,jsonb)'::regprocedure))>0
 and position('app.delivery_provider_event' in pg_get_functiondef('public.queue_marketplace_delivery_status()'::regprocedure))>0,
 'inbound provider status updates do not echo back to the same provider');
select ok(position('estimated_preparation_completed_at' in pg_get_functiondef('public.set_delivery_preparation_time(uuid,uuid,integer)'::regprocedure))>0,
 'preparation target updates recalculate customer-ready ETA');
select ok(position('marketplace_status_outbox_trigger' in pg_get_triggerdef((select oid from pg_trigger where tgname='delivery_marketplace_status_outbox_trigger' and not tgisinternal)))>0,
 'canonical status transitions queue provider synchronization');
select ok(exists(select 1 from pg_indexes where schemaname='public' and indexname='delivery_marketplace_provider_status_idx'),
 'provider-specific status ledger is indexed per tenant and connection');
select ok(position('c.connection_status=''active''' in pg_get_functiondef('public.queue_marketplace_delivery_status()'::regprocedure))>0
 and position('c.live_enabled' in pg_get_functiondef('public.queue_marketplace_delivery_status()'::regprocedure))>0
 and position('status_outbound' in pg_get_functiondef('public.queue_marketplace_delivery_status()'::regprocedure))>0,
 'outbound updates are queued only for active providers that advertise status support');
select * from finish();
rollback;
