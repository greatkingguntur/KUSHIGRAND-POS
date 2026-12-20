# PR5 — Offline reliability and synchronization certification

## Existing foundation retained

PR5 builds on the existing SQLite outbox/inbox and trusted cloud ingestion:
- `SyncQueueRepository`: leased batch claims, attempt counters, capped retry,
  acknowledgements, permanent failures, and dead-letter inspection.
- `SyncInboxRepository`: durable receipt, source-scoped idempotency, payload
  validation, pairing credential checks, and cloud sequence deduplication.
- `SyncInboxProcessor`: transactional domain application and dependency-aware
  deferral rather than prematurely rejecting events whose parent has not arrived.
- `SyncRecoveryRepository`: operator retry of failed events without changing
  their original payload or idempotency key.
- Existing Supabase PR5 sync contract and trusted-ingestion tests remain intact.

## Reliability contract added in this PR

The Web POS adapter can use `web/pos/js/sync-reliability.js` for:
1. Exponential retry starting at one second and capped at fifteen minutes.
2. Dead-letter transition after eight attempts.
3. Deterministic conflict resolution: revision, then update timestamp, then
   lexical source-device ID. Deletes must carry a revision like any other state.
4. Source-scoped idempotency. Exact replay is acknowledged as duplicate;
   reuse of a key with a different fingerprint is rejected as a conflict.

The helper is a contract for adapters, not a substitute for the durable database
or trusted server ingestion. The authoritative receiver must still persist the
idempotency record and business mutation atomically.

## Automated coverage

`web/pos/tests/sync-reliability.test.mjs` verifies retry progression, capped
backoff, deterministic conflict outcomes, key-reuse rejection, and 10,000 unique
events followed by replay of all 10,000 without creating duplicates.

## Explicit verification boundaries

The 10,000-event test is an in-memory deterministic idempotency/load test; it is
not a 10,000-row SQLite/cloud throughput benchmark. The PR does not claim a
24-hour physical restaurant soak, forced device-power-loss test, cross-platform
Android/Web device lab run, encrypted backup export/import, or transactional
restore rollback unless those are separately exercised by the release pipeline.
Those require device/backup integration tests and a controlled environment.
The existing five CI workflows validate repository build, database, website,
and Web POS contracts; they do not by themselves prove every real-world outage
scenario or zero-loss guarantees under arbitrary hardware failure.

## Operator guidance

- Never clear the outbox to resolve a sync problem.
- Retry dead letters only after reviewing the failure reason; preserve the
  original idempotency key.
- A credential failure requires re-pairing through the owner-controlled device
  workflow. Do not retry indefinitely with revoked credentials.
- Compare outbox and inbox counts before and after recovery. A successful send
  is only complete after durable receiver acknowledgement.
