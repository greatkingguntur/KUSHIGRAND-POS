# Advanced Kitchen Display & KOT

This branch implements the eight requested acceptance areas for the kitchen workflow.

## Acceptance checklist

1. **Station-wise automatic order routing**
   - Menu items are assigned to one active kitchen station.
   - Order creation creates one KOT per station, with a unique station-specific ticket number.
   - Items without a station mapping fall back to Main Kitchen.
   - Station creation and menu routing are persisted in the local database and queued for synchronization.

2. **Automatic new-order updates**
   - The kitchen display refreshes active tickets every five seconds.
   - Refreshes do not overlap.
   - The timer is paused when the app leaves the foreground and restarted with an immediate refresh on resume.

3. **Item-level preparation status**
   - Each KOT item independently advances through queued, preparing, ready and served.
   - Item timestamps and immutable events are stored.
   - Ticket and order states are recalculated from all sibling items and station tickets.

4. **Cancellation tickets**
   - An unserved item can be cancelled with a required reason.
   - The cancellation is recorded as an immutable KOT event, audited and queued for terminal synchronization.
   - Fully cancelled station/order states are retained as cancelled.

5. **Modification tickets**
   - An unready item can receive a revised KOT quantity and kitchen instruction with a required reason.
   - The original order/billing line is preserved; the change is represented as a KOT event.
   - The kitchen display shows the latest modification reason and instruction.

6. **Preparation time tracking**
   - Each KOT records its fired time and preparation target.
   - The kitchen display shows elapsed preparation time and highlights overdue tickets.

7. **Multi-station KOT synchronization**
   - Station and menu-route changes are delivered through the durable, idempotent outbox.
   - The master applies station configuration and SKU-based menu routes.
   - The master creates separate station KOTs from synchronized order snapshots.
   - Station KOT status and item status/cancellation/modification events are applied to the corresponding master ticket.
   - Paired terminals pull the master's station/routing snapshot over the authenticated LAN transport.
   - Pending route dependencies are deferred instead of silently routing an order to the default station.

8. **End-to-end kitchen workflow tests**
   - Local multi-station routing, item lifecycle, cancellation and modification tests.
   - Kitchen display auto-refresh and preparation-time widget tests.
   - Master inbox integration tests for station routing, multi-station ticket creation, item events, cancellation, modification and replay.
   - Paired LAN transport tests for master-to-terminal station snapshots and terminal-to-master multi-station KOT/status delivery.

## Relevant implementation

- `lib/data/app_database.dart`
- `lib/data/kitchen_station_repository.dart`
- `lib/data/order_repository.dart`
- `lib/data/sync_inbox_repository.dart`
- `lib/data/sync_inbox_processor.dart`
- `lib/services/lan_sync_transport.dart`
- `lib/services/terminal_sync_runtime.dart`
- `lib/pages/kitchen_page.dart`
- `lib/pages/kitchen_station_management_page.dart`

## Verification note

Automated tests have been added/updated for these workflows. Per the current instruction, no test, analyzer, build, or manual workflow run is being started as part of this push. A green CI run and physical multi-device verification remain separate verification steps and must not be inferred from the presence of the implementation or tests.
