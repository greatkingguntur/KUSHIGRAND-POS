begin;
select plan(11);

insert into auth.users (id,aud,role,email,encrypted_password,email_confirmed_at,raw_app_meta_data,raw_user_meta_data,created_at,updated_at)
values
 ('10000000-0000-4000-8000-000000000011','authenticated','authenticated','pr14-web-a@test.invalid','',now(),'{}'::jsonb,'{}'::jsonb,now(),now()),
 ('10000000-0000-4000-8000-000000000012','authenticated','authenticated','pr14-web-b@test.invalid','',now(),'{}'::jsonb,'{}'::jsonb,now(),now());

insert into public.restaurants (id,name,created_by)
values
 ('20000000-0000-4000-8000-000000000011','PR14 Web Tenant A','10000000-0000-4000-8000-000000000011'),
 ('20000000-0000-4000-8000-000000000012','PR14 Web Tenant B','10000000-0000-4000-8000-000000000012');

insert into public.restaurant_memberships (restaurant_id,user_id,role,status)
values
 ('20000000-0000-4000-8000-000000000011','10000000-0000-4000-8000-000000000011','owner','active'),
 ('20000000-0000-4000-8000-000000000012','10000000-0000-4000-8000-000000000012','owner','active');

-- Bootstrap writes run without an authenticated actor and must not create
-- unattributed events. The authenticated updates below must create attributed
-- Web-source events in the same restaurant feed.
insert into public.hotel_properties (id,restaurant_id,display_name)
values
 ('30000000-0000-4000-8000-000000000011','20000000-0000-4000-8000-000000000011','Tenant A Hotel'),
 ('30000000-0000-4000-8000-000000000012','20000000-0000-4000-8000-000000000012','Tenant B Hotel');

select ok(to_regclass('public.web_sync_device_registry') is not null,
  'tenant-scoped Web source-device registry exists');
select ok((select relrowsecurity from pg_class where oid='public.web_sync_device_registry'::regclass),
  'Web source-device registry has row-level security enabled');
select has_function('public','ensure_web_sync_device',array['uuid','uuid'],
  'Web source-device provisioning helper exists');
select ok(not has_function_privilege('authenticated',
  'public.ensure_web_sync_device(uuid,uuid)','EXECUTE'),
  'authenticated clients cannot provision synthetic devices directly');

set local role authenticated;
select set_config('request.jwt.claim.sub','10000000-0000-4000-8000-000000000011',true);
select set_config('request.jwt.claims','{"sub":"10000000-0000-4000-8000-000000000011","role":"authenticated"}',true);
update public.hotel_properties set display_name='Tenant A Hotel Updated'
 where id='30000000-0000-4000-8000-000000000011';
reset role;

select is((select count(*)::integer from public.cloud_change_events
  where restaurant_id='20000000-0000-4000-8000-000000000011'
    and entity_type='hotel_property' and entity_id='30000000-0000-4000-8000-000000000011'),1,
  'authenticated Web hotel update publishes exactly one shared-feed event');
select ok(exists(
  select 1 from public.web_sync_device_registry registry
  join public.pos_devices d on d.id=registry.device_id and d.restaurant_id=registry.restaurant_id
  where registry.restaurant_id='20000000-0000-4000-8000-000000000011'
    and d.platform='web' and d.app_role='master' and d.status='active'
    and d.registered_by='10000000-0000-4000-8000-000000000011'
), 'Web event source is an active tenant-bound Web device');

set local role authenticated;
select set_config('request.jwt.claim.sub','10000000-0000-4000-8000-000000000012',true);
select set_config('request.jwt.claims','{"sub":"10000000-0000-4000-8000-000000000012","role":"authenticated"}',true);
update public.hotel_properties set display_name='Tenant B Hotel Updated'
 where id='30000000-0000-4000-8000-000000000012';
reset role;

select is((select count(*)::integer from public.cloud_change_events
  where restaurant_id='20000000-0000-4000-8000-000000000012'
    and entity_type='hotel_property' and entity_id='30000000-0000-4000-8000-000000000012'),1,
  'second tenant publishes its own Web hotel event');
select ok(
  (select device_id from public.web_sync_device_registry where restaurant_id='20000000-0000-4000-8000-000000000011')
  is distinct from
  (select device_id from public.web_sync_device_registry where restaurant_id='20000000-0000-4000-8000-000000000012'),
  'each tenant receives a distinct synthetic Web source device');
select is((select count(*)::integer from public.cloud_change_events
  where restaurant_id='20000000-0000-4000-8000-000000000011'
    and entity_id='30000000-0000-4000-8000-000000000012'),0,
  'Web source attribution cannot publish another tenant hotel entity into this tenant feed');

select ok(exists(
  select 1 from pg_trigger where tgname='hotel_amenities_cloud_sync_capture' and not tgisinternal
), 'hotel amenities publish into the shared cloud feed');
select ok(exists(
  select 1 from pg_trigger where tgname='hotel_tariffs_cloud_sync_capture' and not tgisinternal
), 'hotel tariffs publish into the shared cloud feed');

select * from finish();
rollback;
