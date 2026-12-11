# PR4 — Menu and Restaurant Setup Synchronization

This PR extends the merged PR1 sync contract and PR2 transactional ingestion engine. It retains the PR2 dispatcher as the authoritative handler for existing menu categories, base menu item fields and base dining table fields.

## Canonical entities

- Android menu category and item changes now enter the durable outbox; cloud changes apply into the local catalogue. Existing menu categories and items retain stable IDs, GST basis points, vegetarian flag, catalogue source ID/page and review state.
- Web POS direct catalogue/setup writes publish durable feed events through database triggers. Trusted sync ingestion marks its transaction so the trigger does not emit a duplicate event.
- Legacy 29-character Android menu IDs are deterministically mapped to UUID primary keys and retained in sync_source_id; Web-origin changes map back to those source IDs so Android updates the existing row rather than creating a duplicate.
- Menu option groups and menu item options for variants, add-ons, selection rules, prices, availability and ordering.
- Dining table floors/sections.
- Dining tables with section relationship, shape and normalized floor-plan coordinates.

## Consistency and security

- All writes still enter through the trusted sync-batch Edge Function and ingest_sync_operation. Receipt, canonical mutation and change-feed event remain in one transaction.
- The extended dispatcher rechecks active membership and restricts setup/catalogue writes to owner and manager roles.
- Stable UUIDs and payload identity are checked. Upserts use restaurant-scoped conflict keys.
- Table section references are tenant-scoped. Modifier options must belong to the selected menu item and active option group.
- Deletes are reversible soft deletes for sections, groups and options. Existing rows and historical order snapshots are not truncated or rewritten.

## Compatibility boundary

The Web POS uses menu_option_groups and menu_item_options. Android's legacy menu_customization event uses a different local modifier-group shape (group, option and assignment kinds). That adapter still needs to be connected before claiming full Android↔Web modifier parity; this PR does not falsely mark those legacy events as accepted by the cloud dispatcher.

## CI policy

All requested workflows are enabled on every pull request. Public pages are built/validated on PRs; production deployment remains restricted to pushes to main.
