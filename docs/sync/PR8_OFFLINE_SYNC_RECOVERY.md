# PR8 — Offline Sync, Conflict Resolution and Recovery

## Existing architecture retained

PR8 extends the existing SQLite outbox/inbox, trusted Supabase ingestion, ordered cloud change feed, transactional inbox processor, and HTTPS LAN transport. It does not replace the LAN protocol or change the restaurant-local business database.

## Durability and delivery guarantees

- Outbound operations remain in `sync_queue` until a server acknowledgement confirms acceptance or an idempotent duplicate.
- Every retry reuses the original idempotency key and payload. A timeout after a successful server commit is therefore safe to retry.
- Leased `in_progress` events become claimable after lease expiry. Retryable failures use capped exponential backoff.
- Exhausted or explicitly rejected outbound events are retained as `failed` dead letters; they are never silently deleted.
- Inbound LAN and cloud events are persisted in `sync_inbox` before business processing. Duplicate delivery is checked against the scoped idempotency key and immutable event content.
- The cloud cursor advances only after all events in the page are durably present in the inbox. A restart before cursor persistence replays the page safely.
- Domain writes and inbox processed status are committed in one SQLite transaction. An interrupted transaction is rolled back and the event remains available for replay.

## Conflict and delete behavior

- Reuse of an idempotency key with different content is a hard conflict, not a duplicate acknowledgement.
- Domain identity conflicts and unsupported operations are rejected with a stored diagnostic reason; dependency-order conflicts remain deferred in `received` and are retried when their parent arrives.
- Deletes travel as explicit tombstone events and are applied by the domain delete handler. Missing rows are not interpreted as deletes.
- Operators can inspect dead-letter and rejected-inbox summaries without exposing event payloads or device credentials.
- A reviewed outbound dead-letter can be manually re-queued. Its original key and payload are preserved so receiver-side idempotency remains effective. Re-queueing does not bypass server authorization or domain validation.

## LAN compatibility

The existing private-address restriction, TLS fingerprint pinning, device pairing, catalogue snapshot endpoints, and LAN event acknowledgement contract are unchanged. Cloud reconciliation remains additive and cannot disable or replace LAN transport.

## Validation

The PR adds regression tests for explicit dead-letter recovery, idempotency preservation, safe diagnostics, and non-retry of events that are not dead-lettered. Existing queue, inbox, cloud reconciler, and LAN transport suites remain required.
