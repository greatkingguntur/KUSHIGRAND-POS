# PR4 — Accounting & Cash Management

This PR completes the accounting workflows on top of the existing billing ledger and cash-drawer foundation.

## Included
- Cash drawer creation, cashier shift opening/closing, cash-in/out and counted-cash variance.
- Captured cash payments are automatically posted to the active cashier drawer once, using an idempotent payment-attempt reference.
- Expense categories, expense submission/approval and partial/final payment tracking.
- Supplier creation, supplier bills, payment allocation and outstanding balances.
- Customer receivable balances from the existing customer ledger.
- Payment-mode reconciliation from captured payment attempts (not initiated or failed attempts).
- GST summaries split into CGST/SGST or IGST using completed order tax records.
- Daily sales summary, profit-and-loss account balances, refund request and void/cancelled order visibility.
- Day-end close snapshots with sales, captured collections, expenses, refund requests, cashier variance and payment-mode breakdown.
- CSV export of the displayed accounting summary.

## Access and audit
- Financial mutations use authenticated, tenant-scoped RPCs with owner/manager checks; cashiers can manage their own shift.
- Cash movements are immutable and idempotent.
- Day-close snapshots are manager/owner-readable; clients cannot insert or update snapshots directly.
- Reporting views use security_invoker=true so underlying tenant RLS remains effective.

## Calculation notes
- Captured collections come from billing_payment_attempts.status = captured; this is not a bank statement import.
- GST summaries use completed restaurant orders and the GST values stored on those orders.
- P&L reports show posted journal balances only. Expenses or sales not yet journal-posted are not silently treated as ledger entries.
- Supplier and customer balances are operational subledgers; they are not a substitute for audited statutory accounts.
- The day-end snapshot is an operational reconciliation aid, not a statutory close or external bank/UPI settlement confirmation.
