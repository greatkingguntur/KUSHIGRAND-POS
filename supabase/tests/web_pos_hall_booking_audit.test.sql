begin;
select plan(5);
select has_table('public','web_pos_hall_booking_events','Hall booking audit table exists');
select ok((select relrowsecurity from pg_class where oid='public.web_pos_hall_booking_events'::regclass),'Booking audit table enables RLS');
select ok(not has_table_privilege('authenticated','public.web_pos_hall_booking_events','SELECT'),'Authenticated direct audit access is denied');
select ok(exists(select 1 from pg_trigger where tgname='web_pos_hall_booking_audit' and not tgisinternal),'Hall booking audit trigger exists');
select ok(exists(select 1 from pg_indexes where schemaname='public' and indexname='web_pos_hall_booking_events_tenant_booking_idx'),'Booking history index exists');
select * from finish();
rollback;