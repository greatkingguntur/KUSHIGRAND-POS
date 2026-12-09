# PR5A — Hotel Folio Payment Ledger

## Scope
- Add an append-only, tenant-scoped ledger for venue-collected guest folio payments.
- Support cash, UPI, card-terminal and bank-transfer tender types.
- Capture actor, timestamp, optional receipt/reference and notes.
- Add an atomic authenticated RPC that locks the folio, rejects overpayment and closed folios, updates the paid balance and supports idempotent retries.
- Add invoice and settlement timestamp fields as foundations for invoice/checkout batches.

## Explicit exclusions
- No Razorpay, website checkout, subscription billing, pricing or paid-access logic.
- This batch does not yet implement refunds, GST configuration/calculation, printable invoices, cash drawer reconciliation or financial reports.

## Verification
- pgTAP schema and constraint checks are included in supabase/tests/hospitality_folio_payments.test.sql.
- Run Cloud Database CI and app CI on the PR. Live Supabase migration deployment is separate from GitHub merge status.
