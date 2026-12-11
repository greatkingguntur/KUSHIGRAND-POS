# PR1 — Sync Architecture and Data Contract

## Purpose

Establish one versioned, tenant-scoped event contract for Funtastik POS Web and Android. This PR defines the boundary between local application data, trusted cloud ingestion, the durable cloud change feed, and client reconciliation. It does not claim that all POS entities are synchronized yet; entity handlers and canonical writes are delivered by later PRs.

## Architecture

1. **Platform adapters** — Web and Android translate their local/domain models into the shared operation envelope. Platform-specific database names must not leak into the public contract.
2. **Trusted ingestion** — clients submit operations through the authenticated sync API. The server validates actor, restaurant membership, active device, app entitlement, payload shape, and idempotency.
3. **Durable cloud feed** — accepted operations are recorded in `cloud_change_events` with a monotonically increasing `sequence_id`, stable event ID, tenant ID, source device, entity identity, operation, schema version, payload, and creation timestamp.
4. **Client reconciliation** — clients pull feed pages using a sequence cursor, persist incoming events to a durable inbox, skip their own source-device echoes, and advance the cursor only after the page is safely recorded.
5. **Domain application** — platform-specific inbox handlers apply supported entity events transactionally. Unknown entity types must be explicitly rejected or deferred; they must not be silently treated as successful.

Realtime notifications are only a wake-up/refresh mechanism. The durable feed and cursor are the source of truth for recovery.

## Canonical operation envelope

Each submitted operation uses these fields:

| Field | Type | Contract |
|---|---|---|
| `idempotency_key` | string | Stable for retries of the same device operation; 8–160 characters. |
| `restaurant_id` | UUID | Tenant boundary; must match the actor membership and enrolled device. |
| `device_id` | UUID | Active registered source device belonging to the restaurant. |
| `entity_type` | string | Stable, lowercase snake_case domain identifier; 1–80 characters. |
| `entity_id` | string | Stable entity identifier; 1–160 characters. |
| `operation` | enum | `upsert`, `delete`, or `command`. Commands require an explicitly supported handler. |
| `schema_version` | positive integer | Version of the entity payload contract. |
| `payload` | JSON object | Versioned entity data; never a scalar or array. |

The trusted server supplies the actor identity from the authenticated session/device credential. A client-supplied actor ID is not authoritative.

## Cloud feed event envelope

Every event returned by the feed contains:

- `sequence_id`: strictly increasing tenant feed cursor.
- `id`: stable event UUID.
- `source_device_id`: originating registered device UUID; required for own-event suppression and audit.
- `entity_type`, `entity_id`, `operation`, `schema_version`, `payload`.
- `created_at`: server timestamp.

A page returns `changes`, `next_cursor`, `has_more`, and `count`. The cursor must equal the last event sequence in a non-empty page and must not advance when no events are returned.

## Identity, tenancy, and timestamps

- Entity IDs are stable across Web and Android; adapters must preserve IDs when translating records.
- Every operation is scoped to exactly one restaurant. The server verifies the actor membership and device tenant before accepting or returning data.
- `source_device_id` identifies the terminal that originated an event. It is not the user's role or the target device.
- Server event timestamps use PostgreSQL `timestamptz` in UTC. Android local persistence may use UTC epoch milliseconds, but conversion occurs at the adapter boundary.
- Deletion is represented as a durable `delete` event/tombstone; clients must not infer deletion solely from a missing row.

## Idempotency and ordering

- A retry must reuse the original idempotency key and identical operation content.
- Reusing a key with different entity identity, operation, schema version, or payload is an error.
- The server allocates feed sequence IDs; clients must not generate or reorder them.
- A client persists all non-own events to its inbox before advancing its cursor. Replaying a page after a crash must be safe.
- Concurrent edits and domain-specific conflict policy are defined by the entity PRs; this contract does not silently impose last-write-wins.

## Schema evolution

- Start each entity payload at schema version 1.
- Additive optional fields may be introduced without changing the version only when older readers can safely ignore them.
- Breaking field meaning, required-field changes, or incompatible type changes require a new schema version and an explicit compatibility/migration path.
- Readers must reject unsupported future versions with a diagnosable error; they must not corrupt local data.
- Contract changes require matching Web, Android, SQL, and test updates.

## Current implementation baseline and PR1 boundary

The repository already has a trusted ingestion RPC, idempotency receipts, a durable change feed, device enrollment primitives, and a source-device migration. The source-device feed field is essential because Android reconciliation validates it. PR1 documents and regression-tests this contract. The later PRs implement canonical business-table application, complete platform adapters, and the full entity coverage.

## Acceptance checklist

- [ ] The database requires a valid source device on each cloud event.
- [ ] The read-feed function returns `source_device_id` for every event.
- [ ] Only the trusted service role can invoke ingestion and feed-read RPCs.
- [ ] Retries with the same idempotency key cannot create duplicate feed events.
- [ ] Event sequence and page cursor behavior are covered by database tests.
- [ ] Tenant/device ownership is enforced by the trusted database functions.
- [ ] This contract is used as the baseline for PR2–PR12.
