begin;
select plan(11);

select has_function('public','hotel_guest_portal_catalogue',array['text','date','date','integer','uuid']);
select has_function('public','hotel_guest_portal_book',array['text','uuid','date','date','integer','integer','text','text','text','text','uuid']);
select has_function('public','hotel_guest_portal_lookup',array['text','text','text']);
select has_function('public','hotel_guest_portal_cancel',array['text','text','text','text']);
select has_function('public','hotel_guest_portal_modify',array['text','text','text','date','date']);

select ok(has_function_privilege('anon','public.hotel_guest_portal_catalogue(text,date,date,integer,uuid)','EXECUTE')
  and has_function_privilege('anon','public.hotel_guest_portal_book(text,uuid,date,date,integer,integer,text,text,text,text,uuid)','EXECUTE')
  and has_function_privilege('anon','public.hotel_guest_portal_lookup(text,text,text)','EXECUTE')
  and has_function_privilege('anon','public.hotel_guest_portal_cancel(text,text,text,text)','EXECUTE')
  and has_function_privilege('anon','public.hotel_guest_portal_modify(text,text,text,date,date)','EXECUTE'),
  'public portal RPCs are executable by anonymous guests');

select ok(not has_function_privilege('authenticated','public.hotel_guest_portal_book(text,uuid,date,date,integer,integer,text,text,text,text,uuid)','EXECUTE'),
  'authenticated browser sessions cannot call public booking with a different privilege set');

select ok(not has_table_privilege('anon','public.hotel_properties','SELECT')
  and not has_table_privilege('anon','public.hotel_rooms','SELECT')
  and not has_table_privilege('anon','public.hotel_reservations','SELECT'),
  'anonymous users cannot read hotel operational tables directly');

select ok(exists(select 1 from pg_indexes where schemaname='public'
  and indexname='hotel_reservations_room_dates_no_overlap'),
  'reservation overlap exclusion constraint remains enabled');

select ok(exists(select 1 from information_schema.columns where table_schema='public'
  and table_name='hotel_properties' and column_name='public_booking_slug')
  and exists(select 1 from information_schema.columns where table_schema='public'
  and table_name='hotel_reservations' and column_name='guest_portal_access_hash'),
  'property slug and hashed guest verification code are persisted');

select ok(exists(select 1 from information_schema.columns where table_schema='public'
  and table_name='hotel_room_types' and column_name='public_image_urls')
  and exists(select 1 from information_schema.columns where table_schema='public'
  and table_name='hotel_properties' and column_name='public_gallery_urls'),
  'public room and property photo fields are available');

select * from finish();
rollback;
