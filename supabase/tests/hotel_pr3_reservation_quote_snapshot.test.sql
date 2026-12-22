begin;
select plan(5);
select has_column('public','hotel_reservations','package_amount','reservation stores package and add-on amount');
select has_column('public','hotel_reservations','tax_rate','reservation stores the applied tax rate');
select has_column('public','hotel_reservations','quote_snapshot','reservation stores its quote breakdown');
select ok((select column_default like '%0%' from information_schema.columns where table_schema='public' and table_name='hotel_reservations' and column_name='package_amount'),'package amount defaults to zero');
select ok((select column_default like '%{}%' from information_schema.columns where table_schema='public' and table_name='hotel_reservations' and column_name='quote_snapshot'),'quote snapshot defaults to an empty object');
select * from finish();
rollback;
