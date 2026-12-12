begin;
select plan(17);
select has_table('public','hotel_guest_checkin_submissions','digital check-in submissions are persisted');
select has_table('public','hotel_guest_portal_room_service_requests','guest room-service idempotency records are persisted');
select has_column('public','hotel_guest_checkin_submissions','document_storage_path','identity document is stored as a private object path');
select has_column('public','hotel_guest_checkin_submissions','additional_guests','additional room occupants are registered');
select has_column('public','hotel_guest_checkin_submissions','reviewed_by','staff reviewer is audited');
select has_function('public','hotel_guest_portal_menu',array['text']);
select has_function('public','hotel_guest_portal_room_service',array['text','text','text','jsonb','text','uuid']);
select has_function('public','hotel_guest_portal_room_service_status',array['text','text','text']);
select has_function('public','hotel_review_guest_checkin',array['uuid','text','text']);
select ok(has_function_privilege('anon','public.hotel_guest_portal_menu(text)','EXECUTE')
 and has_function_privilege('anon','public.hotel_guest_portal_room_service(text,text,text,jsonb,text,uuid)','EXECUTE')
 and has_function_privilege('anon','public.hotel_guest_portal_room_service_status(text,text,text)','EXECUTE'),
 'guest portal room-service RPCs are executable without exposing operational tables');
select ok(not has_function_privilege('authenticated','public.hotel_guest_portal_room_service(text,text,text,jsonb,text,uuid)','EXECUTE'),
 'authenticated sessions cannot bypass the guest booking credential');
select ok(has_function_privilege('authenticated','public.hotel_review_guest_checkin(uuid,text,text)','EXECUTE')
 and not has_function_privilege('anon','public.hotel_review_guest_checkin(uuid,text,text)','EXECUTE'),
 'only authenticated hotel administrators can review digital check-ins');
select ok(not has_table_privilege('anon','public.hotel_guest_checkin_submissions','SELECT')
 and not has_table_privilege('anon','public.hotel_guest_portal_room_service_requests','SELECT'),
 'anonymous guests cannot read check-in submissions or idempotency records');
select ok(exists(select 1 from pg_constraint where conrelid='public.hotel_guest_portal_room_service_requests'::regclass
 and contype='u' and pg_get_constraintdef(oid)='UNIQUE (hotel_id, request_id)'),
 'room-service request idempotency is enforced per hotel');
select ok((select relrowsecurity from pg_class where oid='public.hotel_guest_checkin_submissions'::regclass)
 and exists(select 1 from pg_policies where schemaname='public' and tablename='hotel_guest_checkin_submissions'
  and policyname='hotel_guest_checkin_staff_read' and qual ilike '%has_hotel_admin_access%'),
 'private check-in records are visible only to hotel administrators');
select ok(exists(select 1 from information_schema.columns where table_schema='public'
 and table_name='restaurant_orders' and column_name='created_by' and is_nullable='YES'),
 'booking-code-authenticated guest orders do not require a POS staff identity');
select ok(exists(select 1 from storage.buckets where id='hotel-guest-identity' and public=false),
 'identity documents remain in private storage');
select * from finish();
rollback;
