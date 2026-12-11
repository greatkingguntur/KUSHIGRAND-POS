# PR5 — Waiter Orders and Kitchen KOT Synchronization

## Scope
- Sync complete waiter/billing order snapshots into the tenant-scoped Web POS operational order model.
- Preserve source order, order-line, KOT-ticket and KOT-item identities so later status events update the original records.
- Carry station-routed KOT tickets and their line assignments in the initial order event.
- Synchronize ticket-level and item-level preparing, ready, served, cancelled and modified states.
- Publish Web-created waiter orders and Web kitchen status changes into the durable cloud change feed for Android terminals.
- Keep immutable order-line price/name/modifier snapshots; KOT quantity and kitchen-note changes do not rewrite the original bill snapshot.

## Consistency and security
- All Android writes continue through `sync-batch` and the trusted `ingest_sync_operation` transaction.
- Cloud order, order-line, ticket and ticket-item mutations are tenant-scoped and idempotent by source identity.
- Waiter order writes require an active owner, manager, server or cashier membership.
- KOT updates require an active owner, manager, server or kitchen membership.
- The canonical writer remains service-role-only; authenticated clients cannot invoke it directly.
- Web-originated order snapshots are emitted by a deferred trigger after order lines have been committed in the same transaction.
- Sync ingestion sets a transaction-local guard so Web feed triggers do not echo accepted Android events back as duplicates.
- KOT ticket aggregation is calculated across every routed ticket; one station becoming ready cannot prematurely mark the full order ready.

## Validation
Required pull-request checks:
- Cloud Database CI
- Flutter CI
- Website Auth and Free Access E2E
- Publish Funtastik public pages (PR build only; production deployment remains main-only)
- Web POS CI

Public website validation is not part of the requested PR5 gate. PR5 remains unmerged until every required check passes.
