begin; select plan(7);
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

insert into public.pos_devices(id,restaurant_id,display_name,app_role,platform,status,registered_by)
values ('30000000-0000-4000-8000-000000000001','20000000-0000-4000-8000-000000000001','Android test','master','android','active','10000000-0000-4000-8000-000000000001');
select ok(not has_function_privilege('authenticated','public.pos_sync_actor_allowed(uuid,uuid,uuid)','execute'),'helper is private');
set local role service_role;
select is(auth.uid(),null::uuid,'service has no end-user identity');
select lives_ok($$select public.read_cloud_changes('10000000-0000-4000-8000-000000000001','20000000-0000-4000-8000-000000000001','30000000-0000-4000-8000-000000000001',0,100)$$,'registered owner can pull');
select lives_ok($$select public.ingest_sync_operation('10000000-0000-4000-8000-000000000001','20000000-0000-4000-8000-000000000001','30000000-0000-4000-8000-000000000001','category-sync-00001','menu_category','40000000-0000-4000-8000-000000000001','upsert',1,'{"id":"40000000-0000-4000-8000-000000000001","name":"Tea","sort_order":0,"is_active":true}')$$,'registered owner can upload');
select throws_ok($$select public.read_cloud_changes('10000000-0000-4000-8000-000000000002','20000000-0000-4000-8000-000000000001','30000000-0000-4000-8000-000000000001',0,100)$$,'42501',null,'reject unrelated user');
reset role;
update public.restaurant_memberships set role='cashier' where restaurant_id='20000000-0000-4000-8000-000000000001';
select throws_ok($$select public.read_cloud_changes('10000000-0000-4000-8000-000000000001','20000000-0000-4000-8000-000000000001','30000000-0000-4000-8000-000000000001',0,100)$$,'42501',null,'reject revoked master role');
select ok(not has_function_privilege('authenticated','public.read_cloud_changes(uuid,uuid,uuid,bigint,integer)','execute'),'direct access denied');
select * from finish();
rollback;
