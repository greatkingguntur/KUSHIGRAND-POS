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

## Modifier compatibility

- Android legacy `menu_customization` group and option events are accepted by the trusted canonical dispatcher and retained in restaurant-scoped source tables. Assignment events resolve the shared menu SKU and project the group/options into a Web option group for each assigned menu item.
- Stable deterministic IDs are used for each per-item projection, while Android group/option IDs are retained in `sync_source_id`. Updates to a shared Android group or option reconcile every existing per-item Web projection.
- Web `menu_option_group` and `menu_item_option` events are translated back into Android's legacy group, option and item-assignment tables. Parent menu-item and option-group references are mapped through source IDs, not guessed from display names.
- Parent dependencies are deferred by the Android inbox processor and retried when the menu item or group arrives. The Android outbox preserves chronological order and uses deterministic dependency tie-breaks so menu items, groups and options precede assignments.
- Android local schema v26 removes the global unique-name restriction on modifier groups. This permits same-named Web groups on different menu items while preserving each item's independent selection rules and options.
- Per-item assignment state is retained separately from the shared Android group definition, so editing a shared group cannot accidentally reactivate an item from which it was unassigned. Replays are idempotent; modifier changes do not rewrite historical order snapshots.
- Soft deletes deactivate the corresponding catalogue records. Unassigning an Android group deactivates only that menu item's projection, preserving other assignments of the shared group.

## CI policy

All requested workflows are enabled on every pull request. Public pages are built/validated on PRs; production deployment remains restricted to pushes to main.
