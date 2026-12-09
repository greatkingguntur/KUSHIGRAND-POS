# Hotel POS roadmap — PR2 Room Operations and Reservations

PR2 builds on the hotel property, room, room-type and tariff foundation delivered by PR1. A feature is counted as implemented only when its workflow is persisted, validated, tenant-isolated, permission-checked and covered by automated tests.

## PR2A — Reservation and room-operations data foundation
- [x] Guest records scoped to a hotel, with contact and identity-reference fields.
- [x] Reservations with dates, guest, room type, optional room allocation, tariff, source, occupancy and amount snapshots.
- [x] Active assigned-room date overlap prevention using a database exclusion constraint.
- [x] Reservation lifecycle statuses: pending, confirmed, checked-in, checked-out, cancelled and no-show.
- [x] Check-in/check-out timestamps and cancellation reason capture.
- [x] Room operation event ledger.
- [x] Hotel membership read policies and hotel-admin mutation policies.
- [x] Guarded reservation lifecycle RPC with room readiness checks and room status/housekeeping updates.
- [ ] Browser reservation calendar and booking workflows.
- [ ] Room assignment and reassignment UI with live availability.
- [ ] Guest profile CRUD UI and guest history.
- [ ] Multi-room reservations and split room allocation.
- [ ] Tariff-derived quote calculation and date/occupancy pricing.
- [ ] Reservation edits, cancellation policy and no-show automation.
- [ ] Operational room board, cleaning queue and maintenance controls.
- [ ] Front-desk arrival/departure workflow and printable folio.
- [ ] End-to-end browser and disposable Supabase migration verification.

## Safety and correctness rules
- Reservation date range is [check-in, check-out); same-day checkout and next check-in may share a room.
- Unassigned reservations are allowed until a physical room is allocated.
- A physical room cannot have overlapping pending, confirmed or checked-in reservations.
- Check-in requires an allocated room and rejects maintenance, blocked, dirty, in-progress or out-of-order rooms.
- Checkout moves the room to Cleaning and housekeeping Dirty; it does not mark the room Available prematurely.
- Cancel/no-show releases a reserved room only when it is still in Reserved status.
- Every mutation is tenant-scoped; cross-hotel references are rejected by composite foreign keys and RLS.

