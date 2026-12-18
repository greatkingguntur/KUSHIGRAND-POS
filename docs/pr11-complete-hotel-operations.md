# PR11 — Complete Hotel Operations

## Scope
PR11 closes the hotel lifecycle across the existing Hotel POS and Guest Portal capabilities. The room catalogue and room types, availability, guest profiles, reservations, public booking, digital check-in/checkout requests, room allocation/transfers, housekeeping, inspection, maintenance, room service, restaurant-to-folio posting, guest folios, advance/payment/refund records, laundry/linen, lost-and-found, tax invoices and occupancy/revenue reporting already exist in earlier hotel PRs. This PR adds a shared, tenant-scoped lifecycle timeline, a guest notification outbox and a consolidated hotel dashboard/report RPC so operational events and financial activity can be reviewed in one place.

## New capabilities
- Idempotent lifecycle event ledger for reservation, arrival, room change, room service, folio charge/payment, checkout, housekeeping, maintenance, laundry and lost-and-found events.
- Tenant-checked event recording; event references are validated against the same hotel.
- Owner/manager-only guest notification queue for email, SMS, WhatsApp and in-app delivery.
- Notification idempotency prevents duplicate queue entries on retries.
- Consolidated dashboard RPC: active room inventory, occupied rooms, arrivals/departures, reservations created, lifecycle activity, folio charges and payments, open folios, queued/failed notifications and recent events.
- Reporting periods are bounded to 366 days and amounts remain integer paise.

## Existing lifecycle capabilities reused
Room/room-type inventory and reservations, Guest Portal public booking and digital check-in, room allocation and room transfers, housekeeping task assignment and inspection, maintenance work orders, room-service ordering and restaurant order transfer, folio charge/payment/refund ledgers, laundry and linen, lost-and-found custody, GST invoice workflows and occupancy/revenue reports are reused rather than duplicated.

## Security
- RLS enabled on new event/outbox tables.
- Event reads require hotel membership; notification reads and enqueue require hotel admin access.
- RPCs validate active user, hotel membership, and tenant ownership of linked reservation/guest/room.
- No anonymous access to operational data or RPCs.
- Notification queueing is not equivalent to message delivery. A configured provider/worker and credentials are required to send email/SMS/WhatsApp messages.

## Validation
- pgTAP tests for schema, RLS and grants.
- Cloud Database CI runs migration and pgTAP.
- Flutter CI, Website Auth and Free Access E2E, Publish Funtastik public pages and Web POS CI are required before merge.

## Deployment boundary
Merging adds the migration to the repository; it does not apply the migration to the live Supabase project. Production migration deployment and notification-provider setup are separate operational steps.
