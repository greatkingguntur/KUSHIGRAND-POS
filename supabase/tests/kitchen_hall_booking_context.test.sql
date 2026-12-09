begin;
select plan(3);
select ok(exists(select 1 from information_schema.columns where table_schema='public' and table_name='restaurant_orders' and column_name='web_pos_hall_booking_id'),'Restaurant orders link to hall bookings');
select ok(exists(select 1 from pg_constraint where conrelid='public.restaurant_orders'::regclass and conname='restaurant_orders_web_pos_hall_booking_fk'),'Hall booking foreign key exists');
select ok(exists(select 1 from pg_indexes where schemaname='public' and indexname='restaurant_orders_hall_booking_idx'),'Hall booking order lookup index exists');
select * from finish();
rollback;