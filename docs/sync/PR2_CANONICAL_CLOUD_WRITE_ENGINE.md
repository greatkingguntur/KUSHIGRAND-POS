# PR2 — Canonical Cloud Write Engine

## Purpose

PR2 extends trusted ingestion so supported operations mutate canonical restaurant records and append the durable cloud feed event in one PostgreSQL transaction. A canonical handler failure rolls back the receipt and feed event; clients cannot observe an accepted event that was not applied to the canonical model.

## Initial entity coverage

This PR intentionally enables a limited first set of explicit, validated handlers:

- `menu_category` → `public.menu_categories`
- `menu_item` → `public.menu_items`
- `dining_table` → `public.dining_tables`

The handlers preserve client-supplied stable UUIDs, scope every write by restaurant, validate required fields and enumerations, enforce owner/manager authorization, and use upsert-by-tenant-and-ID. Deletes are reversible tombstones: categories are deactivated, menu items become unavailable, and tables become inactive. Financial and historical records are not physically deleted.

## Transaction and retry semantics

1. Validate active actor membership, active device, and current app entitlement.
2. Insert the idempotency receipt.
3. If the key already exists, return the prior result only when the complete operation identity and payload match.
4. Apply the canonical entity mutation.
5. Append the durable cloud change event with its source device.
6. Store the feed event ID and cursor in the receipt and update device activity.
7. Commit all changes together.

Any validation, authorization, constraint, or canonical-handler error aborts the transaction. A retry with the same key and identical content returns the original receipt and does not reapply the mutation.

## Security boundary

The dispatcher is executable only by `service_role` and is invoked from the trusted ingestion function. It does not accept table names or column names from the payload. Tenant ID is supplied from the authenticated device context and all entity writes are tenant-qualified. Catalogue and table setup writes require an active owner or manager membership.

## Deliberate scope boundary

This is the first canonical apply slice, not complete POS synchronization. Orders, order items, KOT, payments, hotel entities, inventory and other entity types remain unsupported by the canonical dispatcher in PR2 and must be added with explicit schema and role rules in their respective follow-up PRs. The Edge Function will return a rejected result for unsupported entity types; it must never report them as applied.

## Verification

- `supabase/tests/sync_contract_pr2.test.sql` checks dispatcher installation, service-role-only access, integration with trusted ingestion, tenant scoping, stable-ID upsert behavior, role checks, explicit unknown-type rejection and tombstone support.
- Cloud Database CI validates migrations and SQL tests.
- PR2 is not complete until CI passes and the merged main commit is rechecked.
