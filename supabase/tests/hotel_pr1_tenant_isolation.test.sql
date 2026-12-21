begin;
select plan(8);

-- Isolated fixtures; the transaction is rolled back after assertions.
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

insert into public.hotel_properties (id,restaurant_id,display_name)
values
 ('30000000-0000-4000-8000-000000000001','20000000-0000-4000-8000-000000000001','Tenant A Hotel'),
 ('30000000-0000-4000-8000-000000000002','20000000-0000-4000-8000-000000000002','Tenant B Hotel');

insert into public.hotel_buildings (hotel_id,name)
values
 ('30000000-0000-4000-8000-000000000001','A Building'),
 ('30000000-0000-4000-8000-000000000002','B Building');

set local role authenticated;
select set_config('request.jwt.claim.sub','10000000-0000-4000-8000-000000000001',true);
select set_config('request.jwt.claims','{"sub":"10000000-0000-4000-8000-000000000001","role":"authenticated"}',true);

select ok(public.is_hotel_member('30000000-0000-4000-8000-000000000001'),'Tenant A owner is a member of Hotel A');
select ok(not public.is_hotel_member('30000000-0000-4000-8000-000000000002'),'Tenant A owner is not a member of Hotel B');
select ok(public.has_hotel_admin_access('30000000-0000-4000-8000-000000000001'),'Tenant A owner has Hotel A admin access');
select is((select count(*)::integer from public.hotel_properties),1,'Hotel A owner can see only one hotel property');
select is((select count(*)::integer from public.hotel_buildings),1,'Hotel A owner can see only Hotel A buildings');

select set_config('request.jwt.claim.sub','10000000-0000-4000-8000-000000000002',true);
select set_config('request.jwt.claims','{"sub":"10000000-0000-4000-8000-000000000002","role":"authenticated"}',true);
select ok(public.is_hotel_member('30000000-0000-4000-8000-000000000002'),'Tenant B owner can access Hotel B membership');
select is((select count(*)::integer from public.hotel_properties),1,'Tenant B owner can see only one hotel property');

select is((select count(*)::integer from public.cloud_change_events where restaurant_id in ('20000000-0000-4000-8000-000000000001','20000000-0000-4000-8000-000000000002')),0,'unattributed bootstrap fixtures do not create invalid device-less cloud events');

select * from finish();
rollback;
