# Hotel POS roadmap — PR2: Room Operations and Reservations

**PR2 acceptance scope: 42 features across six modules.** All 42 have implementation in the merged repository. The checks below record implementation status; production acceptance with real hotel data remains a separate manual sign-off.

## Module 8 — Guest Management (7/7)
- [x] 8.1 Create guest profiles from the front desk.
- [x] 8.2 View, edit and archive/restore guest profiles.
- [x] 8.3 Validate guest contact details and prevent duplicate active phone/email profiles within a hotel.
- [x] 8.4 Capture address and identity-document reference safely (only last four reference characters are stored in the UI workflow).
- [x] 8.5 Search and filter guests by name, phone and email.
- [x] 8.6 View guest reservation/stay history with dates, room, status, occupancy and totals.
- [x] 8.7 Reuse an existing guest profile when creating a reservation.

## Module 9 — Reservation and Booking Management (7/7)
- [x] 9.1 Create walk-in, phone, website, OTA, corporate and other reservations.
- [x] 9.2 Edit reservation dates, guest, occupancy, source, tariff and notes.
- [x] 9.3 Confirm and manage pending, confirmed, checked-in, checked-out, cancelled and no-show states.
- [x] 9.4 Cancel with a reason and hotel-configurable cancellation cutoff (default 24 hours; late cancellation requires a detailed reason).
- [x] 9.5 Mark no-shows and release eligible reserved-room allocations.
- [x] 9.6 Support multi-room/group reservations with room allocation records.
- [x] 9.7 View reservation details and audit history.

## Module 10 — Room Allocation and Availability (7/7)
- [x] 10.1 View date-based availability in day, week and month calendar ranges.
- [x] 10.2 Allocate available rooms to reservations.
- [x] 10.3 Reassign rooms with room-readiness and conflict checks.
- [x] 10.4 Prevent overlapping active room reservations and allocations.
- [x] 10.5 Filter availability by room type and adult/child capacity.
- [x] 10.6 Calculate tariff quotes using stay dates, occupancy, extra-adult/child rates and tariff validity.
- [x] 10.7 Keep reservations unassigned when needed and allocate rooms later.

## Module 11 — Check-in and Check-out Operations (7/7)
- [x] 11.1 Show front-desk arrival lists and arrival/departure summaries.
- [x] 11.2 Validate guest, assigned room and room readiness before check-in.
- [x] 11.3 Capture actual adult/child occupancy at check-in and validate room-type capacity.
- [x] 11.4 Extend or shorten stays through reservation editing with availability revalidation.
- [x] 11.5 Check out through the guarded lifecycle workflow and move the room to Cleaning/Dirty.
- [x] 11.6 Generate and print a guest folio/stay summary.
- [x] 11.7 Search check-in/check-out and reservation activity through date-filtered, searchable audit history.

## Module 12 — Housekeeping and Maintenance Operations (7/7)
- [x] 12.1 Display a visual room operations/readiness board with live room and housekeeping states.
- [x] 12.2 Create, assign and complete housekeeping tasks.
- [x] 12.3 Track clean, dirty, in-progress and inspected states.
- [x] 12.4 Record inspection completion and release rooms as ready.
- [x] 12.5 Create and track maintenance work orders with priority, assignment, costs and resolution.
- [x] 12.6 Block rooms under maintenance and prevent reservation allocation.
- [x] 12.7 Preserve room-status, housekeeping, maintenance and reservation audit history.

## Module 13 — Reservation Dashboard and Reporting (7/7)
- [x] 13.1 Reservation availability calendar with day, week and month ranges.
- [x] 13.2 Arrivals, departures, in-house and no-show summaries.
- [x] 13.3 Room-night occupancy, capacity and available-room metrics.
- [x] 13.4 Booking-source mix and reservation trend reports.
- [x] 13.5 Search/filter reservations and guests by date and status.
- [x] 13.6 Export reservation register and occupancy/revenue summary to CSV; print report.
- [x] 13.7 Hotel-scoped dashboard totals and admin-only report/audit access.

## Merged implementation batches

| Batch | Scope | PR | Status |
|---|---|---:|---|
| PR2A | Guest/reservation schema, lifecycle, room-state sync and RLS | [#525](https://github.com/greatkingguntur/KUSHIGRAND-POS/pull/525) | Merged |
| Migration hotfix | Unique Supabase migration versions | [#528](https://github.com/greatkingguntur/KUSHIGRAND-POS/pull/528) | Merged |
| PR2B | Guest profiles, bookings, front-desk overview and availability | [#530](https://github.com/greatkingguntur/KUSHIGRAND-POS/pull/530) | Merged |
| PR2C | Multi-room allocation, housekeeping and maintenance | [#533](https://github.com/greatkingguntur/KUSHIGRAND-POS/pull/533) | Merged |
| PR2D | Guest archive/audit, printable folio and reporting | [#537](https://github.com/greatkingguntur/KUSHIGRAND-POS/pull/537) | Merged |
| PR2E | Actual occupancy, cancellation policy, capacity search and final history workflows | [#540](https://github.com/greatkingguntur/KUSHIGRAND-POS/pull/540) | Merged |

## Verification evidence

- Cloud Database CI passed for the PR2A–PR2E database changes, including the PR2E migration and pgTAP assertions.
- Flutter CI passed on the final PR2E head; Flutter analysis and automated tests completed successfully.
- Public website validation passed on the final PR2E head.
- Website Auth and Free Access E2E passed on the final PR2E head.
- All implementation batches above are merged into the actual `main` branch.
- The Supabase migrations are included in the repository and validated by isolated CI. A live production Supabase migration rollout and end-to-end testing with a real hotel tenant have not been claimed here; complete that operational acceptance before production use.

## Core correctness and security rules

- Reservation date ranges use [check-in, check-out); same-day checkout and next check-in may share a room.
- Unassigned reservations are supported until physical rooms are allocated.
- Active assigned-room overlaps are rejected across single-room and multi-room allocations.
- Check-in requires an allocated, ready room and validates actual occupancy against room-type capacity.
- Checkout moves the room to Cleaning/Dirty; it is not marked Available prematurely.
- Cancellation/no-show releases only eligible reserved allocations.
- Hotel-scoped foreign keys, RLS and admin-guarded RPCs protect cross-hotel data and mutations.
- Identity-document reference input stores only the last four characters in the guest workflow.
