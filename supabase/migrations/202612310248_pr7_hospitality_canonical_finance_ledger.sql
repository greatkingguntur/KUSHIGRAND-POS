-- PR7: establish hospitality_* as the only writable hotel financial ledger.
-- The legacy hotel_* folio tables remain intact for historical inspection; their
-- rows are NOT copied because no verified crosswalk guarantees one-to-one
-- reservation/stay/payment reconciliation. All new finance writes use the
-- hospitality_* RPCs and their tenant-scoped idempotency/audit controls.
begin;

create or replace function public.reject_legacy_hotel_folio_ledger_write()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  raise exception
    'Legacy hotel folio ledger is read-only. Use the hospitality guest folio finance workflow.'
    using errcode = '55000';
end;
$$;

revoke all on function public.reject_legacy_hotel_folio_ledger_write() from public, anon, authenticated;

drop trigger if exists hotel_guest_folios_legacy_read_only on public.hotel_guest_folios;
create trigger hotel_guest_folios_legacy_read_only
before insert or update or delete on public.hotel_guest_folios
for each row execute function public.reject_legacy_hotel_folio_ledger_write();

drop trigger if exists hotel_guest_folio_charges_legacy_read_only on public.hotel_guest_folio_charges;
create trigger hotel_guest_folio_charges_legacy_read_only
before insert or update or delete on public.hotel_guest_folio_charges
for each row execute function public.reject_legacy_hotel_folio_ledger_write();

drop trigger if exists hotel_guest_folio_payments_legacy_read_only on public.hotel_guest_folio_payments;
create trigger hotel_guest_folio_payments_legacy_read_only
before insert or update or delete on public.hotel_guest_folio_payments
for each row execute function public.reject_legacy_hotel_folio_ledger_write();

comment on table public.hotel_guest_folios is
  'DEPRECATED legacy folio store. Read-only; use hospitality_guest_folios as the canonical hotel finance ledger.';
comment on table public.hotel_guest_folio_charges is
  'DEPRECATED legacy folio charge store. Read-only; use hospitality_folio_charges.';
comment on table public.hotel_guest_folio_payments is
  'DEPRECATED legacy folio payment store. Read-only; use hospitality_folio_payments.';

commit;
