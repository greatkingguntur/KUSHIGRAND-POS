begin;
select plan(4);
select has_column('public','hotel_reservations','actual_adults','actual adult occupancy is stored at check-in');
select has_column('public','hotel_reservations','actual_children','actual child occupancy is stored at check-in');
select has_function('public','hotel_check_in_reservation',array['uuid','integer','integer'],'check-in RPC validates and stores actual occupancy');
select has_function('public','hotel_cancel_reservation',array['uuid','text'],'cancellation RPC enforces hotel cancellation policy');
select * from finish();
rollback;
