# PR8 — Restaurant, Hotel and Enterprise Operational Workflows

## Scope delivered by this PR

This PR adds a shared, framework-independent operational acceptance rules module and Node tests. It provides consistent validation primitives for existing and future restaurant and hospitality workflow screens and APIs.

### Implemented and covered by automated tests
- Validate dine-in, takeaway and delivery order commands, including mandatory table reference for dine-in.
- Validate table merge/split/transfer allocation commands and reject duplicate or self-targeting allocations.
- Validate kitchen ticket item routing against configured kitchen stations.
- Validate allowed kitchen ticket state transitions.
- Validate hotel room state transitions.
- Reconcile inventory quantities across opening stock, receipts, sales, wastage and adjustments, returning explicit variance.
- Calculate event deposit, charge, payment and overpayment balances using integer paise.
- Enforce tenant identity on operational records at the shared validation boundary.
- Normalize operational audit events with actor, tenant, entity, action and timestamp attribution.

### Files
- `web/pos/js/operational-workflow-rules.js`
- `web/pos/tests/operational-workflow-rules.test.mjs`

## Acceptance test results vs product completion

These tests validate shared domain rules. They do not prove that every existing screen, database mutation, background job, printer, payment terminal or external integration is connected end-to-end. In particular, this PR does not claim completion of:
- Live restaurant order lifecycle across all Android and Web POS clients.
- Real table merge/split/transfer persistence or concurrent-session behavior.
- Live KOT dispatch, kitchen station printer routing or service notifications.
- Recipe-level inventory deduction, purchase receiving and supplier reconciliation across all screens.
- CRM, loyalty, reservations, waitlist, attendance, payroll and multi-outlet live acceptance.
- Hotel availability, guest identity capture, room assignment/transfer, housekeeping, room service and folio checkout end-to-end.
- Hall booking, catering, event deposits, settlement and cancellation workflows.
- PDF/CSV export parity or a full business-day operational acceptance run.

Those items require workflow-specific UI/API integration, tenant-scoped database verification, and test fixtures against the supported environments. They must be marked complete only after evidence exists.

## Required CI
- Cloud Database CI
- Flutter CI
- Website Auth and Free Access E2E
- Publish Funtastik public pages
- Web POS CI

## Release evidence
A green CI run proves the repository's configured automated checks passed for that commit. It does not establish real-device, live Supabase, physical printer, external payment provider or full-day restaurant/hotel acceptance unless those tests are explicitly included in the workflow.
