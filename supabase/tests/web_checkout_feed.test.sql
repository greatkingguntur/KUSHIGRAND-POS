begin; select plan(4);
insert into auth.users (id,aud,role,email,encrypted_password,email_confirmed_at,raw_app_meta_data,raw_user_meta_data,created_at,updated_at)
values
 ('10000000-0000-4000-8000-000000000001','authenticated','authenticated','hotel-owner-a@test.invalid','',now(),'{}'::jsonb,'{}'::jsonb,now(),now()),
 ('10000000-0000-4000-8000-000000000002','authenticated','authenticated','hotel-owner-b@test.invalid','',now(),'{}'::jsonb,'{}'::jsonb,now(),now());

insert into public.restaurants (id,name,created_by)
values
 ('20000000-0000-4000-8000-000000000001','Hotel Tenant A','10000000-0000-4000-8000-000000000001'),
 ('20000000-0000-4000-8000-000000000002','Hotel Tenant B','10000000-0000-4000-8000-000000000002');

insert into public.restaurant_memberships (restaurant_id,user_id,role,status)
values
 ('20000000-0000-4000-8000-000000000001','10000000-0000-4000-8000-000000000001','owner','active'),
 ('20000000-0000-4000-8000-000000000002','10000000-0000-4000-8000-000000000002','owner','active');

insert into public.restaurant_orders(id,restaurant_id,created_by,status,subtotal_paise,total_paise,sync_source_id)
values ('30000000-0000-4000-8000-000000000001','20000000-0000-4000-8000-000000000001',
'10000000-0000-4000-8000-000000000001','served',1000,1000,'terminal-order-1');
insert into public.restaurant_order_items(restaurant_id,order_id,item_name,quantity,unit_price_paise,status)
values ('20000000-0000-4000-8000-000000000001','30000000-0000-4000-8000-000000000001','Tea',1,1000,'served');
set constraints all immediate;
set local role authenticated;
select set_config('request.jwt.claim.sub','10000000-0000-4000-8000-000000000001',true);
select lives_ok($$select public.complete_billing_checkout('20000000-0000-4000-8000-000000000001',
'30000000-0000-4000-8000-000000000001',0,'none',0,'[{"method":"upi","amount_paise":1000}]','checkout-test-01')$$,'capture succeeds');
select lives_ok($$select public.complete_billing_checkout('20000000-0000-4000-8000-000000000001',
'30000000-0000-4000-8000-000000000001',0,'none',0,'[{"method":"upi","amount_paise":1000}]','checkout-test-01')$$,'checkout replay succeeds');
reset role;
select is((select count(*) from public.cloud_change_events where entity_type='payment'
 and payload->>'order_id'='terminal-order-1'),1::bigint,'checkout replay emits no duplicate');
select ok(exists(select from public.cloud_change_events p join public.cloud_change_events o
 on p.restaurant_id=o.restaurant_id and p.sequence_id<o.sequence_id
 where p.restaurant_id='20000000-0000-4000-8000-000000000001'
 and p.entity_type='payment' and p.payload->>'order_id'=o.entity_id
 and p.payload->>'amount_paise'='1000' and p.payload->>'method'='upi'
 and o.entity_type='order' and o.payload->>'status'='completed'),'payment precedes completion');
select * from finish();
rollback;
