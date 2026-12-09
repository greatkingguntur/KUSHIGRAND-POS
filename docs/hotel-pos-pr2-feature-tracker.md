# Hotel POS roadmap — PR2: Room Operations and Reservations

PR2 contains 42 acceptance features across six modules. A feature is marked complete only after its user workflow, persistence, validation, hotel-tenant isolation, permission checks and automated coverage are present. Database groundwork alone does not complete a browser workflow.

## Module 8 — Guest Management (7)
- [ ] 8.1 Create guest profiles from the front desk.
- [ ] 8.2 View, edit and archive guest profiles.
- [ ] 8.3 Validate guest contact details and prevent duplicate profiles within a hotel.
- [ ] 8.4 Capture guest address and identity-document details securely.
- [ ] 8.5 Search and filter guests by name, phone and email.
- [ ] 8.6 Show guest reservation, stay and visit history.
- [ ] 8.7 Reuse an existing guest profile when creating a reservation.

## Module 9 — Reservation and Booking Management (7)
- [ ] 9.1 Create walk-in, phone, website, OTA and corporate reservations.
- [ ] 9.2 Edit reservation dates, guest, occupancy, source and notes.
- [ ] 9.3 Confirm and manage reservation lifecycle states.
- [ ] 9.4 Cancel reservations with reason and policy validation.
- [ ] 9.5 Mark no-shows and release eligible room allocations.
- [ ] 9.6 Support group and multi-room bookings.
- [ ] 9.7 View reservation details and booking audit history.

## Module 10 — Room Allocation and Availability (7)
- [ ] 10.1 View date-based room availability calendar.
- [ ] 10.2 Allocate an available room to a reservation.
- [ ] 10.3 Reassign rooms with conflict and readiness checks.
- [ ] 10.4 Prevent overlapping active reservations for the same room.
- [ ] 10.5 Search availability by room type, capacity and occupancy.
- [ ] 10.6 Calculate quotes from tariffs, dates and occupancy.
- [ ] 10.7 Support unassigned reservations and later allocation.

## Module 11 — Check-in and Check-out Operations (7)
- [ ] 11.1 Front-desk arrivals list for the selected business date.
- [ ] 11.2 Check-in validation for guest, room readiness and allocation.
- [ ] 11.3 Capture check-in time and actual occupancy.
- [ ] 11.4 Extend or shorten a stay with availability revalidation.
- [ ] 11.5 Check-out workflow with final room and guest validation.
- [ ] 11.6 Generate and print a guest folio / stay summary.
- [ ] 11.7 Maintain a searchable check-in/check-out activity history.

## Module 12 — Housekeeping and Maintenance Operations (7)
- [ ] 12.1 Visual room operations board with live room states.
- [ ] 12.2 Create, assign and complete housekeeping tasks.
- [ ] 12.3 Track clean, dirty, in-progress and inspected states.
- [ ] 12.4 Record room inspection and release rooms as ready.
- [ ] 12.5 Create and track maintenance work orders.
- [ ] 12.6 Block rooms under maintenance and prevent allocation.
- [ ] 12.7 Preserve room-status and task audit history.

## Module 13 — Reservation Dashboard and Reporting (7)
- [ ] 13.1 Reservation calendar with day, week and month views.
- [ ] 13.2 Arrivals, departures, in-house and no-show summaries.
- [ ] 13.3 Occupancy and room availability metrics.
- [ ] 13.4 Booking source and reservation trend reports.
- [ ] 13.5 Reservation and guest search with date/status filters.
- [ ] 13.6 Export reservation and occupancy reports.
- [ ] 13.7 Hotel-scoped dashboard totals and report access controls.

## PR2A implementation evidence
- [x] Guest and reservation relational schema with hotel-scoped references.
- [x] Reservation lifecycle values, stay dates and check-in/check-out timestamps.
- [x] Database exclusion constraint for overlapping active assigned-room date ranges.
- [x] Room state synchronization on reservation lifecycle changes.
- [x] Reservation operation event ledger.
- [x] Hotel membership read and hotel-admin mutation RLS policies.
- [x] Guarded reservation lifecycle RPC and room-readiness checks.
- [x] pgTAP schema and room-state synchronization tests; latest PR2A Cloud Database CI and Flutter CI passed.

The PR2A evidence items above are foundational implementation checks, not substitutes for the 42 user-facing acceptance features. The 42 feature boxes remain unchecked until each complete workflow is delivered and tested.

## Safety and correctness rules
- Reservation date range is [check-in, check-out); same-day checkout and next check-in may share a room.
- Unassigned reservations are allowed until a physical room is allocated.
- A physical room cannot have overlapping pending, confirmed or checked-in reservations.
- Check-in requires an allocated room and rejects maintenance, blocked, dirty, in-progress or out-of-order rooms.
- Checkout moves the room to Cleaning and housekeeping Dirty; it does not mark the room Available prematurely.
- Cancel/no-show releases a reserved room only when it is still in Reserved status.
- Every mutation is tenant-scoped; cross-hotel references are rejected by composite foreign keys and RLS.

## PR2B delivery status
- Guest & Reservations browser workspace added and linked from Hotel Master POS.
- Guest create/edit, protected delete, contact duplicate checks, search, identity-reference capture, reservation history and guest reuse are implemented in the page.
- Reservation create/edit, source, dates, occupancy, tariff rate quote, room selection, discounts/tax, filtering, lifecycle RPC actions and a room-night availability grid are implemented.
- Front-desk arrivals/departures summary is implemented; printable folio and detailed check-in/departure history are still pending.
- These workflow items remain unverified until the updated-base Cloud Database CI, Flutter CI and browser E2E checks pass. Do not count them complete before then.

## PR2C delivery status
- Multi-room reservation allocation table and atomic room-assignment RPC are implemented with hotel scoping, room-type validation, and date-overlap checks.
- Reservation UI supports multiple room allocations and restores assignments while editing.
- Housekeeping queue supports task type, priority, due date, staff assignment and task lifecycle.
- Maintenance work orders support issue, priority, staff assignment, estimated/actual cost and resolution lifecycle.
- Room readiness board displays operational and housekeeping states; task completion and maintenance work-order changes synchronize room states.
- PR2C feature completion remains pending Cloud Database CI and browser workflow verification.

## PR2D delivery status
- Printable guest folio action added to each reservation, showing guest, stay, room, charges and hotel details.
- Hotel reservation reports page provides date/status/guest filters, arrivals, departures, in-house and no-show counts, room-night occupancy, booking-source mix, reservation register and room-operation history.
- CSV export and print-report actions are implemented.
- Day/week/month grouping is available for reservation trend reporting.
- PR2D items remain pending workflow CI and browser verification.

- Guest profiles support archive/restore without deleting reservation history; active/archived/all filters are available.
- Guest, reservation, room, housekeeping and maintenance changes write hotel-scoped audit/room-operation events.
- The availability calendar offers day, week and month ranges.
- Guest archive and room-state audit schema assertions are included in pgTAP.

## PR2E delivery status
- Guest contact validation now validates phone format and prevents duplicate active phone/email profiles; only the last four identity-reference characters are retained.
- Guest history view lists reservations, stay dates, room, status, actual occupancy and totals.
- Cancellation uses a policy-aware RPC: default 24-hour cutoff; late cancellations require a detailed reason.
- Availability calendar filters by room type and adult/child capacity.
- Check-in captures actual adult/child occupancy and validates room-type capacity.
- Reservation and guest audit history is searchable by record reference, action and details.
- These final acceptance items are pending PR2E database and browser CI before being counted complete.
