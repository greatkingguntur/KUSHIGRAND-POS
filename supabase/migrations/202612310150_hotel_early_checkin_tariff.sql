-- PR: Hotel early check-in tariff configuration and reservation snapshots.
-- Fees are configured per room on the tariff and snapshotted as a total
-- reservation charge when early check-in is requested.
begin;

alter table public.hotel_tariffs
  add column if not exists early_check_in_enabled boolean not null default false,
  add column if not exists early_check_in_fee numeric(12,2) not null default 0;

alter table public.hotel_reservations
  add column if not exists early_check_in_requested boolean not null default false,
  add column if not exists early_check_in_fee numeric(12,2) not null default 0;

do $$
begin
  if not exists (
    select 1 from pg_constraint
    where conrelid = 'public.hotel_tariffs'::regclass
      and conname = 'hotel_tariffs_early_check_in_fee_nonnegative'
  ) then
    alter table public.hotel_tariffs
      add constraint hotel_tariffs_early_check_in_fee_nonnegative
      check (early_check_in_fee >= 0);
  end if;
  if not exists (
    select 1 from pg_constraint
    where conrelid = 'public.hotel_reservations'::regclass
      and conname = 'hotel_reservations_early_check_in_fee_nonnegative'
  ) then
    alter table public.hotel_reservations
      add constraint hotel_reservations_early_check_in_fee_nonnegative
      check (early_check_in_fee >= 0);
  end if;
end;
$$;

comment on column public.hotel_tariffs.early_check_in_enabled is
  'Whether this tariff permits the guest to request early check-in.';
comment on column public.hotel_tariffs.early_check_in_fee is
  'Early check-in surcharge per room in the hotel currency.';
comment on column public.hotel_reservations.early_check_in_requested is
  'Whether early check-in was requested for this reservation.';
comment on column public.hotel_reservations.early_check_in_fee is
  'Snapshotted total early check-in charge for this reservation.';

commit;
