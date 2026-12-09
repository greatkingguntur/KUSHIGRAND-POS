begin;
alter table public.restaurant_orders add column if not exists web_pos_hall_booking_id uuid;
do $$ begin
 if not exists(select 1 from pg_constraint where conrelid='public.restaurant_orders'::regclass and conname='restaurant_orders_web_pos_hall_booking_fk') then
  alter table public.restaurant_orders add constraint restaurant_orders_web_pos_hall_booking_fk foreign key(restaurant_id,web_pos_hall_booking_id) references public.web_pos_hall_bookings(restaurant_id,id) on delete restrict;
 end if;
end $$;
create index if not exists restaurant_orders_hall_booking_idx on public.restaurant_orders(restaurant_id,web_pos_hall_booking_id) where source='function_hall';
commit;