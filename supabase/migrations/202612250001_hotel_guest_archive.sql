-- PR2B: soft-archive guest profiles without breaking reservation history.
begin;

alter table public.hotel_guests
  add column if not exists archived_at timestamptz;

create index if not exists hotel_guests_active_search_idx
  on public.hotel_guests(hotel_id,lower(full_name),created_at desc)
  where archived_at is null;

create index if not exists hotel_guests_archived_idx
  on public.hotel_guests(hotel_id,archived_at desc)
  where archived_at is not null;

comment on column public.hotel_guests.archived_at is
  'Soft-archive timestamp. Reservations remain linked to the guest for audit and stay history.';

commit;
