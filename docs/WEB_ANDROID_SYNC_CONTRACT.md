# Funtastik POS Web + Android Sync Contract

Status: PR1 foundation contract, version 1  
Applies to: Flutter Web, Android, Supabase sync API, and the existing LAN adapter.

## Goals and invariants

- Web and Android use the same canonical entity names, identity rules, envelope, and operation semantics.
- Restaurant ownership is server-verified from the authenticated actor, active membership, and registered device. A client-supplied `restaurant_id` is a scope hint, never authorization.
- IDs are stable across retries and platforms. Existing IDs are preserved during mapping; do not regenerate IDs during import or synchronization.
- Timestamps are UTC. Monetary values are integer paise. Device-local timestamps are metadata only and must not determine cloud ordering.
- Delivery is at-least-once. The receiver applies an operation at most once using its idempotency key.
- Cloud change events are append-only. Deletion is represented by a tombstone, not physical removal from the feed.
- Realtime is a wake-up signal only. Durable cursor reads are the recovery mechanism.

## Canonical entity names

Names are lower snake case and are part of the versioned protocol. New names require a contract update and compatibility tests.

| Domain | Canonical entity names |
|---|---|
| Restaurant and access | `restaurant`, `restaurant_profile`, `restaurant_membership`, `staff_member`, `staff_permission`, `pos_device` |
| Catalogue | `menu_category`, `menu_item`, `menu_variant`, `modifier_group`, `modifier_option`, `kitchen_station`, `menu_station_route` |
| Restaurant setup | `dining_floor`, `dining_section`, `dining_table`, `reservation` |
| Orders and kitchen | `customer`, `order`, `order_item`, `order_event`, `kitchen_ticket`, `kitchen_ticket_item` |
| Billing | `bill`, `payment`, `refund`, `credit_note`, `receipt`, `cash_drawer_session`, `cash_drawer_movement` |
| Inventory | `ingredient`, `recipe`, `recipe_ingredient`, `supplier`, `purchase`, `purchase_item`, `stock_movement` |
| Hotel | `hotel_property`, `hotel_room_type`, `hotel_room`, `hotel_reservation`, `hotel_guest`, `hotel_guest_stay`, `housekeeping_task`, `maintenance_work_order`, `room_operation_event`, `guest_folio`, `folio_payment`, `folio_refund` |
| Audit and sync | `audit_event`, `sync_operation_receipt`, `sync_change_event` |

An entity name identifies the domain aggregate, not necessarily a physical table name. Child records that must be independently synchronized receive their own canonical name; otherwise they are carried in the parent aggregate payload with stable child IDs.

## Operation envelope (schema version 1)

Every upload operation and every change-feed event uses the same identity and version metadata. Change-feed events MUST include `source_device_id`.

```json
{
  "protocol_version": 1,
  "operation_id": "globally-unique-operation-id",
  "idempotency_key": "stable-key-for-this-operation",
  "restaurant_id": "restaurant-id",
  "source_device_id": "registered-device-id",
  "actor_user_id": "authenticated-user-id",
  "entity_type": "menu_item",
  "entity_id": "stable-entity-id",
  "operation": "upsert",
  "schema_version": 1,
  "created_at": "2026-12-11T07:25:31.000Z",
  "updated_at": "2026-12-11T07:25:31.000Z",
  "correlation_id": "optional-workflow-id",
  "payload": {}
}
```

Required fields are non-null except `correlation_id`. The server derives actor identity from the verified session and verifies that the device belongs to the same active restaurant. The server must not trust the actor or tenant values merely because they appear in JSON. The server assigns the durable change-feed `sequence_id` and authoritative `created_at`.

### Operation semantics

- `upsert`: create or update the identified entity after authorization, schema, ownership, and version checks.
- `delete`: create a tombstone for the identified entity. The tombstone includes the entity ID, deletion time, actor, source device, and entity version. Consumers retain it until the server's retention/acknowledgement policy permits compaction.
- `command`: request a domain transition (for example settle, refund, cancel, check-in, or mark-ready). Commands are validated against current server state and role permissions; they are not generic row replacement.

An idempotency key is unique within `(restaurant_id, source_device_id)`. Reuse with an identical operation returns the original receipt/result. Reuse with different entity, operation, schema version, or payload is a permanent conflict and must not mutate data.

## Versioning and compatibility

- `protocol_version` versions the envelope and transport semantics.
- `schema_version` versions the payload for a particular `entity_type`.
- A server advertises supported protocol and entity schema versions during bootstrap.
- Additive optional fields do not require a major version change. Renaming/removing fields, changing meaning/units, or changing requiredness requires a new schema version.
- Readers must ignore unknown optional fields and reject unsupported required versions with a structured `unsupported_schema_version` error.
- During rollout, server readers accept the current and immediately previous supported schema version where a deterministic adapter exists. Writers emit only the server-advertised version.
- Never reinterpret a historical payload in place. Use an explicit adapter and preserve the original receipt/event.

## Ordering, cursors, and acknowledgements

- The cloud feed is ordered by monotonically increasing restaurant-scoped `sequence_id`, then event ID as a deterministic tie-breaker.
- Clients request events strictly after the last locally committed cursor. The cursor advances in the same local transaction that commits the corresponding inbox events.
- A page's `next_cursor` is the greatest sequence actually returned; an empty page returns the input cursor. `has_more` indicates that another page may exist.
- Clients acknowledge uploaded operations only after the server returns `accepted` or `duplicate` with the original receipt. A timeout is unknown outcome and must be retried with the same idempotency key.
- Clients must not advance a download cursor merely because a realtime notification was received.
- A change event carries `source_device_id` so a client can identify its own originating writes without dropping other devices' changes.

## Structured result and error contract

Per-operation result statuses: `accepted`, `duplicate`, `retryable`, `rejected`.

Errors use `{ "code": "...", "message": "...", "retryable": false, "details": {} }`. Messages are safe for operator display; details must not expose secrets or data from another tenant.

| Code | Meaning | Retry |
|---|---|---|
| `unauthenticated` | Missing, invalid, or expired session/device credential | After re-authentication |
| `device_revoked` | Device is inactive or revoked | No |
| `tenant_forbidden` | Actor/device is not an active member of the restaurant | No |
| `permission_denied` | Role lacks permission for the entity/command | No |
| `entity_not_owned` | Entity belongs to another restaurant | No |
| `invalid_payload` | Payload fails required-field or domain validation | No, until corrected |
| `unsupported_schema_version` | Payload version is not supported | No, until upgraded |
| `idempotency_conflict` | Key reused for a different operation | No |
| `version_conflict` | Stale update requires reconciliation | No, until resolved |
| `invalid_transition` | Requested command is not valid for current state | No |
| `rate_limited`, `temporarily_unavailable`, `network_error` | Transient infrastructure limit/failure | Yes, with capped backoff |

## Conflict policy

- Menu and configuration: compare entity versions; stale edits return `version_conflict`.
- Orders and KOT: append lifecycle events and validate state transitions; do not last-write-wins whole aggregates.
- Payments, refunds, settlements, folios, and cash movements: idempotent server-authoritative commands with immutable financial history.
- Inventory: append idempotent movements; derive balances transactionally.
- Tables and reservations: validate assignments/capacity transactionally.
- Hotel stays, room allocation, housekeeping, and maintenance: preserve event history and validate lifecycle transitions.
- Delete: tombstone and explicit conflict/revival rules; never silently erase a record still referenced by an order, payment, folio, or audit record.

## Existing implementation compatibility

The current Android SQLite outbox/inbox and LAN transport remain supported during cloud rollout. The cloud migrations already add `cloud_change_events.source_device_id` and return it from `read_cloud_changes`; PR1 locks that behavior into the shared contract and tests. No existing restaurant, user, staff, role, permission, menu, order, or hotel data is rewritten by this contract-only change.
