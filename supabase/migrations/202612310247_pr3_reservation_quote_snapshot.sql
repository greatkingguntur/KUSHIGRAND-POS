-- PR3: persist the complete authoritative reservation quote snapshot.
begin;

alter table public.hotel_reservations
  add column if not exists package_amount numeric(12,2) not null default 0,
  add column if not exists booking_reference text,
  add column if not exists tax_rate numeric(7,4) not null default 0,
  add column if not exists quote_snapshot jsonb not null default '{}'::jsonb;

do $$
begin
  if not exists (select 1 from pg_constraint where conrelid='public.hotel_reservations'::regclass and conname='hotel_reservations_package_amount_nonnegative') then
    alter table public.hotel_reservations add constraint hotel_reservations_package_amount_nonnegative check (package_amount >= 0);
  end if;
  if not exists (select 1 from pg_constraint where conrelid='public.hotel_reservations'::regclass and conname='hotel_reservations_tax_rate_range') then
    alter table public.hotel_reservations add constraint hotel_reservations_tax_rate_range check (tax_rate between 0 and 100);
  end if;
end;
$$;

create unique index if not exists hotel_reservations_booking_reference_unique
  on public.hotel_reservations(hotel_id, booking_reference)
  where booking_reference is not null and length(trim(booking_reference)) > 0;

comment on column public.hotel_reservations.booking_reference is 'External booking reference supplied by OTA, website, corporate partner or phone booking source.';
comment on column public.hotel_reservations.package_amount is 'Snapshotted package and add-on amount included in the reservation quote.';
comment on column public.hotel_reservations.tax_rate is 'Tax percentage used when the reservation quote was calculated.';
comment on column public.hotel_reservations.quote_snapshot is 'Immutable-at-booking quote breakdown returned by hotel_quote_reservation.';

commit;
