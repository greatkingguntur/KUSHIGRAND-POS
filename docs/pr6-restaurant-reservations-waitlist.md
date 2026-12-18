# PR6 — Restaurant Reservations & Waitlist

## Included
- Restaurant table seating capacity and reservation calendar metadata.
- Tenant-scoped table availability RPC with capacity and overlapping-booking checks.
- Reservation creation with generated reference, guest details, duration, table allocation and optional deposit.
- Deposit ledger with payment mode and actor attribution.
- Staff walk-in registration through the same reservation workflow.
- Digital waitlist with queue position and estimated waiting time.
- Reservation status lifecycle for seating, completion, cancellation and no-show.
- Web POS More workspace for reservation creation, availability, calendar, operations and waitlist.

## Security and integrity
- Authenticated restaurant membership and role checks on RPCs.
- Tenant IDs are included in table relationships and queries.
- RLS enabled on waitlist and deposit ledger; anonymous direct reads are denied.
- Reservation allocation is serialized by restaurant/time advisory lock and revalidates table capacity and overlapping assignments inside the transaction.
- Deposit collection is recorded in a separate immutable insert-only ledger for authenticated users; the reservation summary stores the aggregate amount.

## Scope notes
- The UI records reservation state and deposits; it does not itself send SMS, WhatsApp, email or push confirmations/reminders. Those require a configured messaging provider and scheduled delivery.
- Customer-facing public booking is not enabled in this PR because it requires a public booking endpoint, spam/rate limiting and an operator approval policy. The staff-facing workspace is live for authenticated restaurant roles.
- Reservation-to-order conversion is represented by the reservation's optional order link at schema level; automated order creation remains in the billing workflow rather than creating duplicate orders here.
- Waitlist estimates are staff-entered estimates, not predictive guarantees.
