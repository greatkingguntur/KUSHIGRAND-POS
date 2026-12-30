# PR14 — Complete Restaurant and Hotel Two-Way Synchronization

## Objective

Certify one shared synchronization engine for restaurant and hotel entities across Android, LAN, Cloud and Web. This PR reuses the durable Android `sync_queue`, `sync_inbox`, the trusted Supabase ingestion API, the ordered `cloud_change_events` feed, and the Web database change-capture path. It must not introduce a second hotel-only transport or bypass tenant/device authorization.

## Acceptance rules

- Every outbox event keeps its original idempotency key and payload across retries.
- Android persists an inbound event before advancing the cloud cursor.
- A cloud page is accepted only when its events are strictly ordered and its cursor equals the last returned sequence.
- A repeated event with identical content is a duplicate; reuse of the same key with different content is a conflict.
- Cloud sequence is the monotonic per-tenant event version used by Android to reject stale updates for the same entity.
- Business writes and their outbox event are atomic on Android. Domain writes and inbox processed status are atomic on Android.
- Financial records use their payment/refund/folio lifecycle. Room allocation conflicts are rejected by database constraints/guards; synchronization must not silently overwrite them.
- LAN is additive to cloud synchronization. Realtime is a wake-up signal, never the durable source of truth.
- A passing source-level test does not constitute physical Android certification. PR15 records the real-device release evidence.

## Verification snapshot — 2026-12-30

The PR14 implementation is merged into `main`. The latest verified main commit is `f6448683e693e546388a75d65019e47bc54f8af9`. On that exact commit, Cloud Database CI, Flutter CI, Website Auth and Free Access E2E, Publish Funtastik public pages, Web POS CI, and Android APK Artifact all completed successfully. This confirms the automated repository suites ran green; it does **not** certify every matrix item independently, prove deployed production Cloud/Web behavior, or replace physical Android validation. The matrix below records that boundary explicitly.

## 16-point acceptance matrix

| # | Requirement | Automated evidence in repository | PR14 verification |
|---:|---|---|---|
| 1 | Hotel-domain cloud event publishing | `202612310228_hotel_cloud_change_capture.sql`, `202612310229_hotel_cloud_change_device_attribution.sql`, PR14 authenticated Web capture migration and `supabase/tests/pr14_authenticated_web_hotel_change_capture.test.sql` | Automated SQL suite is present and Cloud Database CI passed on main SHA `f6448683e693e546388a75d65019e47bc54f8af9`; production Web/Cloud certification remains pending |
| 2 | Shared cloud change feed for hotel entities | `202612310230_pr3_shared_sync_event_identity.sql`; `cloud_change_feed_read.test.sql`; `hotel_sync_contract_pr7.test.sql`; PR14 two-tenant Web feed test | Automated CI passed on main SHA `f6448683e693e546388a75d65019e47bc54f8af9`; retain item-level and production verification limits |
| 3 | Android inbox event handlers | `test/data/sync_inbox_processor_test.dart`: hotel amenities/tariffs, dependency ordering, room hierarchy, tombstones and invalid snapshots | Automated CI passed on main SHA `f6448683e693e546388a75d65019e47bc54f8af9`; retain item-level and production verification limits |
| 4 | Entity version tracking | `test/data/sync_entity_version_repository_test.dart`; hotel cloud-sequence test in `sync_inbox_processor_test.dart` | Automated CI passed on main SHA `f6448683e693e546388a75d65019e47bc54f8af9`; retain item-level and production verification limits |
| 5 | Reject stale remote updates | `sync_inbox_processor_test.dart`: stale hotel event does not replace the newer room-type snapshot | Automated CI passed on main SHA `f6448683e693e546388a75d65019e47bc54f8af9`; retain item-level and production verification limits |
| 6 | Android SQLite schema upgrades | `lib/data/app_database.dart`; `test/data/app_database_test.dart` | Automated CI passed on main SHA `f6448683e693e546388a75d65019e47bc54f8af9`; retain item-level and production verification limits; upgrade tests must pass on the PR head |
| 7 | Durable Android outbox | `test/data/hotel_workspace_repository_test.dart`; new paired-LAN hotel outbox/restart test in `test/services/lan_sync_transport_test.dart` | Automated CI passed on main SHA `f6448683e693e546388a75d65019e47bc54f8af9`; retain item-level and production verification limits |
| 8 | Web reconciliation | New `202612310253_pr14_authenticated_web_hotel_change_capture.sql` provisions a tenant-scoped Web source device; `supabase/tests/pr14_authenticated_web_hotel_change_capture.test.sql` exercises authenticated Web updates for two tenants; `sync_contract_pr4.test.sql` covers restaurant catalogue capture | Automated CI passed on main SHA `f6448683e693e546388a75d65019e47bc54f8af9`; retain item-level and production verification limits; new behavioral SQL test must pass on PR head |
| 9 | Shared event IDs | `202612310230_pr3_shared_sync_event_identity.sql`; new LAN/Cloud shared-origin receipt test in `test/data/sync_inbox_repository_test.dart` | Automated CI passed on main SHA `f6448683e693e546388a75d65019e47bc54f8af9`; retain item-level and production verification limits |
| 10 | Idempotent event processing | `supabase/tests/trusted_sync_ingestion.test.sql`; Android inbox/queue tests | Automated CI passed on main SHA `f6448683e693e546388a75d65019e47bc54f8af9`; retain item-level and production verification limits |
| 11 | Duplicate event prevention | Shared receipt unique key, feed origin identity index, Android inbox duplicate/conflicting-key tests, and new LAN/Cloud cross-transport deduplication test | Automated CI passed on main SHA `f6448683e693e546388a75d65019e47bc54f8af9`; retain item-level and production verification limits |
| 12 | Financial conflict protection | `202612310231_pr4_financial_room_conflict_protection.sql`; `supabase/tests/pr6_billing_financial_sync.test.sql`; hotel folio lifecycle tests | Automated CI passed on main SHA `f6448683e693e546388a75d65019e47bc54f8af9`; retain item-level and production verification limits |
| 13 | Room allocation conflict protection | `202612310241_pr3_cross_table_room_allocation_guard.sql`; `supabase/tests/hotel_pr2_room_allocation_housekeeping_test.sql` | Automated CI passed on main SHA `f6448683e693e546388a75d65019e47bc54f8af9`; retain item-level and production verification limits |
| 14 | Offline recovery and automatic retry | `test/data/sync_queue_repository_test.dart`, `test/data/sync_recovery_repository_test.dart`, LAN restart/reconnect test, `test/services/terminal_background_sync_test.dart` | Automated CI passed on main SHA `f6448683e693e546388a75d65019e47bc54f8af9`; retain item-level and production verification limits |
| 15 | Sync monitoring and operator recovery controls | `supabase/tests/pr5_offline_recovery_sync_monitoring.test.sql`; `web/pos/tests/pr5-sync-health-dashboard.test.mjs`; `lib/pages/sync_health_page.dart` | Automated CI passed on main SHA `f6448683e693e546388a75d65019e47bc54f8af9`; retain item-level and production verification limits |
| 16 | Android ↔ LAN ↔ Cloud ↔ Web end-to-end certification | Android hotel outbox → paired LAN → Master inbox test added in PR14; authenticated Web hotel mutations → tenant-scoped source device → shared cloud feed SQL test; Web-originated hotel feed → Android inbox reconciliation test added in PR14 | Automated Automated CI passed on main SHA `f6448683e693e546388a75d65019e47bc54f8af9`; retain item-level and production verification limits; the Cloud feed boundary is contract-tested with a deterministic client, while production Cloud/Web and physical Android device certification remains a PR15 release gate |

## New PR14 integration tests

### Authenticated Web-to-Android feed publishing

A new database migration adds a stable synthetic Web source device per restaurant. Direct authenticated Web Hotel POS mutations—including amenity and tariff changes—are attributed to that device and published into the same `cloud_change_events` feed as paired Android events. The migration preserves real paired-device attribution, skips service-role canonical writes so they are not duplicated, serializes source-device creation per tenant, and rejects cross-tenant actor attribution. `supabase/tests/pr14_authenticated_web_hotel_change_capture.test.sql` exercises two authenticated tenants, verifies one feed event per update, checks distinct tenant-bound Web source devices, verifies amenity/tariff triggers are installed, and proves that one tenant's entity does not appear in the other tenant's feed.


`test/services/lan_sync_transport_test.dart` now exercises a real two-database Android-terminal/Master LAN session for a hotel property, building, floor, room type and room:

1. The Android hotel repository writes each local snapshot and durable outbox event.
2. The terminal database is closed and reopened before delivery to simulate an Android process restart.
3. The paired terminal sends the shared outbox through the existing TLS-pinned LAN transport.
4. The Master authenticates the paired device, persists the inbox receipts and applies the dependency-ordered hotel snapshots.
5. The test verifies all five hotel entities are present on the Master and that replay does not create duplicates.

The test shares the existing restaurant order fixture in the same test setup, demonstrating that hotel and restaurant operations use the same outbox, transport, inbox and processor.

## Required CI gates

All five required checks passed on the current main SHA recorded above. The PR14 implementation is already merged; these are post-merge regression results, not a claim of production certification:

1. Cloud Database CI
2. Flutter CI
3. Website Auth and Free Access E2E
4. Publish Funtastik public pages
5. Web POS CI

A green run on an earlier commit is not evidence for the final PR head. Fix every failed check and rerun it before merge.

## Manual certification — release gate

Automated CI cannot prove a production Android phone exchanged data with the deployed Cloud and Web services. Record evidence for both directions using synthetic data and two isolated test tenants before marking cross-platform certification complete:

- Android → LAN Master → Cloud feed → Web visibility.
- Web → Cloud feed → Android inbox → native Hotel POS visibility.
- Restaurant order, KOT, payment and inventory updates in both directions.
- Hotel property, amenities, tariffs, rooms, guests, reservations, allocations, housekeeping and folio updates in both directions.
- Duplicate delivery, lost acknowledgement, offline restart, retry/backoff and cursor recovery.
- Stale update rejection and concurrent room allocation conflict.
- Payment/refund replay does not duplicate financial effects.
- Tenant A cannot read or mutate Tenant B data.
- Device revocation prevents subsequent sync.

Do not record guest personal data, payment credentials, pairing tokens, device secrets or service-role keys.

## Release decision

PR14 is merged. Automated CI is green on the recorded main SHA. Full production Cloud/Web and physical Android certification remain **not verified** and must not be marked complete until the evidence listed above is recorded.
