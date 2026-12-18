# PR2 — Inventory Automation

## Implemented

- Added cloud-side stock consumption when a billing order transitions to completed. The database trigger runs in the same transaction as checkout, so insufficient tracked menu stock or recipe ingredient stock aborts checkout and its payment writes.
- Deducts direct tracked menu-item stock and recipe ingredients using the ordered quantity (stored in thousandths) and immutable, tenant-scoped movement keys.
- Makes order completion consumption idempotent and restores sale movements only when a completed order is fully cancelled or voided. Partial payment refunds do not automatically return stock.
- Added ingredient supplier receipt lots with invoice, lot number, received quantity, unit cost and expiry date.
- Added role-gated ingredient wastage, physical stock count, and inter-location transfer RPCs with paired transfer ledger entries.
- Added tenant-RLS-aware inventory valuation / low-stock and expiry-alert reporting views.
- Extended ingredient and menu stock movement ledgers with sale, void, wastage, transfer and count movement types.

## Existing foundations reused

The Flutter app already had recipe-based consumption on order creation, transaction rollback for insufficient stock, order-void reversals, ingredient and menu stock ledgers, supplier purchase receipts, and idempotent LAN sync. This PR adds the cloud billing completion boundary and missing cloud inventory lifecycle operations rather than duplicating those app-side services.

## Operational rules

- A bill consumes stock only when its order is completed by Billing POS.
- Cancelled order lines are excluded from consumption.
- Full cancellation/void of a completed order restores the original sale movement. A partial refund alone does not restore stock because it does not prove goods were returned.
- Low-stock is exposed as a queryable status; notification delivery still depends on the configured notification channel.
- Expiry alerts cover expired lots and lots expiring within 30 days; the view labels the next seven days separately.
- Transfer movements are recorded as balanced outbound/inbound ledger entries with source and destination locations; the restaurant-wide ingredient total remains unchanged.
- Ingredient unit costs are stored in paise per base unit; valuation is an estimate using the most recently received lot cost.

## Validation

Required before merge:
- Cloud Database CI
- Flutter CI
- Website Auth and Free Access E2E
- Publish Funtastik public pages
- Web POS CI

No production Supabase migration is deployed by opening or merging this PR.
