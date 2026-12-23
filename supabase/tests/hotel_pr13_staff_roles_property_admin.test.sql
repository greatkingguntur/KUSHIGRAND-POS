begin;
select plan(8);
insert into auth.users (id,aud,role,email,encrypted_password,email_confirmed_at,raw_app_meta_data,raw_user_meta_data,created_at,updated_at)
values
 ('41000000-0000-4000-8000-000000000001','authenticated','authenticated','pr13-owner@test.invalid','',now(),'{}','{}',now(),now()),
 ('41000000-0000-4000-8000-000000000002','authenticated','authenticated','pr13-manager@test.invalid','',now(),'{}','{}',now(),now()),
 ('41000000-0000-4000-8000-000000000003','authenticated','authenticated','pr13-other@test.invalid','',now(),'{}','{}',now(),now());
insert into public.restaurants(id,name,created_by)
values ('42000000-0000-4000-8000-000000000001','PR13 Hotel A','41000000-0000-4000-8000-000000000001'),
       ('42000000-0000-4000-8000-000000000002','PR13 Hotel B','41000000-0000-4000-8000-000000000003');
insert into public.restaurant_memberships(restaurant_id,user_id,role,status)
values ('42000000-0000-4000-8000-000000000001','41000000-0000-4000-8000-000000000001','owner','active'),
       ('42000000-0000-4000-8000-000000000001','41000000-0000-4000-8000-000000000002','manager','active'),
       ('42000000-0000-4000-8000-000000000002','41000000-0000-4000-8000-000000000003','owner','active');
insert into public.hotel_properties(id,restaurant_id,display_name)
values ('43000000-0000-4000-8000-000000000001','42000000-0000-4000-8000-000000000001','PR13 Hotel A'),
       ('43000000-0000-4000-8000-000000000002','42000000-0000-4000-8000-000000000002','PR13 Hotel B');
set local role authenticated;
select set_config('request.jwt.claim.sub','41000000-0000-4000-8000-000000000001',true);
select set_config('request.jwt.claims','{"sub":"41000000-0000-4000-8000-000000000001","role":"authenticated"}',true);
select ok(exists(select 1 from public.hotel_departments where hotel_id='43000000-0000-4000-8000-000000000001') is false,'Departments are created explicitly per property');
select ok((select count(*) from public.hotel_roles where hotel_id='43000000-0000-4000-8000-000000000001' and role_key in ('manager','front_desk','housekeeping','finance'))=4,'Four hotel system roles are seeded for each property');
select ok(public.has_hotel_permission('43000000-0000-4000-8000-000000000001','hotel.staff.manage'),'Owner has staff administration permission');
select ok(public.has_hotel_permission('43000000-0000-4000-8000-000000000001','hotel.roles.manage'),'Owner has role administration permission');
select ok(public.has_hotel_permission('43000000-0000-4000-8000-000000000001','hotel.profile.manage'),'Owner has property settings permission');
select set_config('request.jwt.claim.sub','41000000-0000-4000-8000-000000000002',true);
select set_config('request.jwt.claims','{"sub":"41000000-0000-4000-8000-000000000002","role":"authenticated"}',true);
select ok(public.has_hotel_permission('43000000-0000-4000-8000-000000000001','hotel.staff.manage'),'Hotel manager has administration access');
select ok(not public.has_hotel_permission('43000000-0000-4000-8000-000000000002','hotel.staff.manage'),'Manager cannot administer another tenant property');
select set_config('request.jwt.claim.sub','41000000-0000-4000-8000-000000000003',true);
select set_config('request.jwt.claims','{"sub":"41000000-0000-4000-8000-000000000003","role":"authenticated"}',true);
select is((select count(*)::integer from public.hotel_properties),1,'Other tenant sees only its own hotel property');
select * from finish();
rollback;
