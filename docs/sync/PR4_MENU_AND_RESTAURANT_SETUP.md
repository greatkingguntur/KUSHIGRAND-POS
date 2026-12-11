# PR4 — Menu and Restaurant Setup Synchronization

This PR extends the merged PR1 sync contract and PR2 transactional ingestion engine. It retains the PR2 dispatcher as the authoritative handler for existing menu categories, base menu item fields and base dining table fields.

## Canonical entities

- Existing menu categories and menu items, plus GST basis points, vegetarian flag, catalogue source ID/page and review state.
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
