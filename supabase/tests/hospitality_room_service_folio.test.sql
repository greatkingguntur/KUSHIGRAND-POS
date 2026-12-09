begin;
select plan(5);
select has_table('public','hospitality_guest_folios','Guest folios table exists');
select has_table('public','hospitality_folio_charges','Folio charges table exists');
select has_column('public','restaurant_orders','hospitality_stay_id','Room service orders link to guest stays');
select has_function('public','place_hospitality_room_service_order',array['uuid','uuid','jsonb','text'],'Trusted room service ordering RPC exists');
select ok(exists(select 1 from pg_constraint where conrelid='public.restaurant_orders'::regclass and conname='restaurant_orders_source_check'),'Restaurant orders source constraint exists');
select * from finish();
rollback;
