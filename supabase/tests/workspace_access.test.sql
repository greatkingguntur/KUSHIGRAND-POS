begin;
select plan(14);
select ok(not has_table_privilege('anon','public.pos_access_signals','SELECT'),'private audit');
select ok(not has_table_privilege('authenticated','public.pos_access_signals','INSERT'),'no client forgery');
select ok(not has_function_privilege('anon','public.my_pos_sessions()','EXECUTE'),'sessions require authentication');
select ok(not has_function_privilege('anon','public.set_pos_staff_role(uuid,uuid,text)','EXECUTE'),'no anonymous role changes');
select is((select count(*) from public.my_pos_sessions()),0::bigint,'no sessions without identity');
select throws_ok($$select public.set_pos_staff_role(gen_random_uuid(),gen_random_uuid(),'owner')$$,'42501','Invalid role change','cannot promote to owner');
select throws_ok($$select public.set_pos_staff_role(gen_random_uuid(),gen_random_uuid(),'manager')$$,'42501','Invalid role change','no actor cannot change role');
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


insert into public.restaurant_memberships(restaurant_id,user_id,role,status)
values ('20000000-0000-4000-8000-000000000001','10000000-0000-4000-8000-000000000002','server','active');
set local role authenticated;
select set_config('request.jwt.claim.sub','10000000-0000-4000-8000-000000000001',true);
select lives_ok($$select public.set_pos_staff_role('20000000-0000-4000-8000-000000000001','10000000-0000-4000-8000-000000000002','cashier')$$,'owner can change staff role');
select throws_ok($$select public.set_pos_staff_role('20000000-0000-4000-8000-000000000002','10000000-0000-4000-8000-000000000002','cashier')$$,'42501','Active owner required','cannot administer another outlet');
select is((select count(*) from public.pos_access_signals where user_id<>'10000000-0000-4000-8000-000000000001'),0::bigint,'events are user scoped');
select set_config('request.jwt.claim.sub','10000000-0000-4000-8000-000000000002',true);
select ok(public.has_restaurant_role('20000000-0000-4000-8000-000000000001',array['cashier']),'new role works');
reset role;
update public.restaurant_memberships set status='suspended' where role='cashier' and user_id='10000000-0000-4000-8000-000000000002';
select ok(not public.has_restaurant_role('20000000-0000-4000-8000-000000000001',array['cashier']),'suspension revokes at next operation');
delete from public.restaurant_memberships where user_id='10000000-0000-4000-8000-000000000002' and role='cashier';
select ok(exists(select from auth.users where id='10000000-0000-4000-8000-000000000002'),'membership removal preserves account');
select ok(public.has_restaurant_role('20000000-0000-4000-8000-000000000002',array['owner']),'other tenant remains intact');
select * from finish();
rollback;
