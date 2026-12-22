# PR7 — Guest Folios, Billing, Invoices and Cash Drawer

## Financial source-of-truth decision

The canonical financial ledger is the existing `hospitality_*` schema:
- `hospitality_guest_folios` and `hospitality_folio_charges`
- `hospitality_folio_payments`, `hospitality_folio_adjustments`
- `hospitality_invoices` and `hospitality_invoice_lines`
- `hospitality_folio_refunds`, `hospitality_credit_notes`, and `hospitality_folio_financial_audit`
- `hospitality_cash_drawer_sessions` and `hospitality_cash_drawer_movements`

Android `HotelFinancePage` and the Web Hospitality finance workflows already use these records and trusted RPCs. Do not add a second ledger or duplicate charges/payments into `hotel_*`.

## Legacy `hotel_*` folio tables

The older `hotel_guest_folios`, `hotel_guest_folio_charges`, and `hotel_guest_folio_payments` tables are a separate model keyed by hotel/reservation rather than restaurant/stay. The existing sync canonical-entity allowlist also exposes these legacy entities. PR7 adds database write guards and marks the tables deprecated/read-only so stale sync events or old clients cannot silently create a competing financial truth.

Existing legacy rows are retained for audit/reconciliation. They are deliberately not auto-migrated: migration requires a verified one-to-one mapping from hotel reservation to hospitality stay and a reconciliation of charges, collected payments, refunds, tax and outstanding balances. No legacy row is deleted by this change.

## Write rules

- All charge, payment, refund, invoice, checkout and drawer mutations must use the authenticated hospitality RPCs.
- Amounts remain integer paise.
- Payment/refund/drawer retries must use stable idempotency keys.
- Financial history is append-only; do not edit or delete posted transactions.
- Checkout remains blocked until the canonical folio payment ledger reconciles and the outstanding balance is zero.
- Android finance and Web finance must read the same hospitality rows.

## Verification boundary

The migration and pgTAP test verify that legacy ledger tables reject writes while the canonical hospitality tables remain available. This does not certify live production data reconciliation, physical Android workflows, or end-to-end Android/Web settlement; those remain release gates.
