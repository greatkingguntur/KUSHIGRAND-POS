begin;
create extension if not exists pgtap with schema extensions;
select plan(6);

select has_function('public','reject_legacy_hotel_folio_ledger_write',array[]::text[],
  'Legacy ledger write guard exists');
select ok(exists(select 1 from pg_trigger where tgrelid='public.hotel_guest_folios'::regclass
  and tgname='hotel_guest_folios_legacy_read_only' and not tgisinternal),
  'Legacy folio header writes are blocked');
select ok(exists(select 1 from pg_trigger where tgrelid='public.hotel_guest_folio_charges'::regclass
  and tgname='hotel_guest_folio_charges_legacy_read_only' and not tgisinternal),
  'Legacy folio charge writes are blocked');
select ok(exists(select 1 from pg_trigger where tgrelid='public.hotel_guest_folio_payments'::regclass
  and tgname='hotel_guest_folio_payments_legacy_read_only' and not tgisinternal),
  'Legacy folio payment writes are blocked');
select ok(to_regclass('public.hospitality_guest_folios') is not null
  and to_regclass('public.hospitality_folio_charges') is not null
  and to_regclass('public.hospitality_folio_payments') is not null,
  'Canonical hospitality ledger remains available');
select ok(position('read-only' in lower(coalesce(obj_description('public.hotel_guest_folios'::regclass,'pg_class'),'')))>0,
  'Legacy table is documented as read-only');

select * from finish();
rollback;
