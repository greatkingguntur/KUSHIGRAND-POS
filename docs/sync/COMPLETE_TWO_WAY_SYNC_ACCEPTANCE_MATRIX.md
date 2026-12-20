# Complete Restaurant and Hotel Two-Way Sync — Single-PR Acceptance Matrix

Branch: `feature/complete-two-way-restaurant-hotel-sync`
Base: `main` at `f09e5adfff8e1fcae2e7b2ee6f2a5a2553a047db`

This document is an implementation gate, not a claim that the requirements are complete. A requirement may be marked complete only after code-path inspection and automated tests prove it.

## Mandatory requirements

| # | Requirement | Baseline verified on main | Completion evidence required |
|---:|---|---|---|
| 1 | Restaurant entities replicate in both directions | Partial. Existing restaurant event handlers and Web sync paths exist; complete entity coverage and round-trip proof not established. | Entity-by-entity Web→cloud→Android and Android→cloud→Web tests, including updates and tombstones. |
| 2 | Hotel entities replicate in both directions | Gap. No hotel-domain handlers found in Android sync inbox. | Guest, room, reservation, stay, housekeeping, maintenance, folio and other supported hotel entities round-trip on Android and Web. |
| 3 | Durable cloud event publishing | Foundation exists: trusted ingestion and cloud change feed. | Every supported domain mutation writes an atomic durable event with stable ID and tenant/device identity. |
| 4 | Android inbox application | Partial. Existing handlers are restaurant-focused. | Typed, transactional handlers for every supported restaurant and hotel event; unknown versions/types reject safely. |
| 5 | Android outbox and Web reconciliation | Partial. Android outbox/reconciler foundations exist. | Web-originated and Android-originated writes use the same durable contract, with acknowledgements and replay safety. |
| 6 | Shared event IDs and idempotency | Foundation exists. | Same event identity preserved across LAN/cloud; content mismatch rejected; duplicate delivery has no duplicate side effects. |
| 7 | Entity versions | Backend foundation only. | Version checks integrated into all supported write paths and client state; stale writes become explicit conflicts. |
| 8 | Safe cursor advancement | Implemented foundation. | Regression tests prove inbox durability before cursor advance, empty-page behavior, crash/replay, and malformed-page rejection. |
| 9 | LAN/cloud duplicate prevention | Partial. | Shared idempotency identity and cross-transport dedupe tests for both directions. |
| 10 | Offline recovery | Foundation exists. | Disconnect/restart/lease-expiry/retry/dead-letter/recovery tests for restaurant and hotel events. |
| 11 | Financial conflict protection | Incomplete. | Immutable ledger/payment rules; duplicate settlement/refund prevention; explicit review path for conflicting financial operations. |
| 12 | Room-allocation conflict protection | Gap. | Atomic server-side overlap prevention and concurrent reservation/transfer tests across devices. |
| 13 | Sync health monitoring | Partial. | Tenant/device-scoped lag, queue, failure, conflict and last-success metrics surfaced in UI/API. |
| 14 | Recovery controls | Incomplete. | Authorized inspect/retry/reconcile controls with audit trail; no secret or private payload leakage. |
| 15 | Additive Supabase migrations | Foundation exists. | New migrations are additive, ordered, checksum-manifested and pass clean-install plus upgrade CI. |
| 16 | Android database upgrades | Not verified. Current main reports AppDatabase schemaVersion 29. | Bump schema version, add idempotent upgrade path, and test upgrades from supported prior versions without data loss. |

## Merge gate

- All 16 rows have implementation evidence and automated tests.
- Restaurant and hotel sync pass round-trip tests in both directions.
- Financial and room-allocation concurrency tests pass.
- Android upgrade tests pass from existing supported schema versions.
- Cloud Database CI, Flutter CI, Website Auth and Free Access E2E, Publish Funtastik public pages, Web POS CI, and public website validation all pass on the final PR head SHA.
- No merge while any requirement is partial, foundation-only, incomplete, or unverified.

## Baseline code observations

- `lib/data/app_database.dart` on main declares `schemaVersion = 29`.
- `lib/data/sync_inbox_processor.dart` has restaurant event cases (including menu, table, order, payment, KOT, inventory and supplier flows); no hotel-domain inbox cases were found in the audited switch.
- `lib/data/sync_queue_repository.dart` provides leased delivery, retry/backoff, acknowledgement and failed-event handling.
- `lib/services/cloud_sync_reconciler.dart` persists cloud events to the inbox before advancing the cursor.
- `supabase/migrations/202612210002_cross_platform_sync_versions_conflicts.sql` adds entity-version and conflict-ledger foundations, but the audit did not establish end-to-end enforcement across all domain writes.
- Existing sync architecture docs explicitly distinguish the initial contract/foundation from later complete entity coverage.

This matrix must be updated with concrete code/test references as each requirement is implemented. Do not mark a row complete based solely on schema/table existence.
