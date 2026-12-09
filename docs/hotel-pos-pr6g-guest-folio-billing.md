# PR6G — Guest Folio Billing, Charges & Settlement

## Scope delivered
- Add an authenticated, tenant-role-checked RPC for room tariff, laundry and additional-service charges.
- Calculate room tariff server-side from the room's configured tariff and tariff basis using the actual check-in timestamp; browser-supplied tariff values are ignored for this charge type.
- Require an active guest stay and an open folio; the first valid charge can create the running folio.
- Use a tenant-scoped idempotency key to prevent duplicate charge posting on retries.
- Keep room-service and restaurant food/beverage posting on their existing transactional order paths.
- Add charge entry to the Master POS Hospitality Checkout workspace, with charge history, balance, discounts, split venue payments and invoice settlement.
- Preserve the existing GST invoice snapshot and refund/credit-note workflow.

## Security and accounting rules
- Charge posting is available only to authenticated owner, manager or server roles for the supplied restaurant tenant.
- Checked-out/inactive stays and closed folios reject new charges.
- Direct browser INSERT/UPDATE/DELETE access to the charge ledger remains denied; writes use the trusted SQL RPC.
- Amounts are stored as integer paise; manual service quantities and prices are validated and bounded.
- Discounts remain owner/manager-approved with a reason and immutable adjustment history.
- Payment collection remains at the venue (cash, UPI, card terminal or bank transfer). No website subscription payment flow is introduced.

## Tests and verification
- Added pgTAP coverage for the charge RPC, tenant-scoped idempotency index, RLS and grants.
- Added Node tests for laundry/additional-service charge input validation.
- Web POS CI includes public website validation and browser authentication tests.
- Cloud Database CI runs all Supabase migrations and pgTAP tests.
- Live Supabase migration application and production browser verification remain separate deployment checks.
