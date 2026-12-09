begin;
select plan(3);
select has_column('public','hotel_guests','archived_at','guest profiles support soft archive');
select has_index('public','hotel_guests','hotel_guests_active_search_idx','active guest search has a hotel-scoped index');
select has_index('public','hotel_guests','hotel_guests_archived_idx','archived guest lookup has a hotel-scoped index');
select * from finish();
rollback;
