# PR1 — Enterprise Reliability & Security

## Existing foundations retained
The main branch already contains registered POS devices, hash-only device credentials, owner/manager credential rotation and revocation, trusted sync ingestion, idempotency receipts, durable cloud change feed, offline batch/conflict tables, per-device cursors, audit events, role permissions, and validated local SQLite backup/restore.

## This PR adds
- An owner/manager-only health snapshot RPC scoped to one restaurant.
- Device presence derived from the server-recorded last-seen timestamp (online means active and seen within five minutes; pending/revoked are distinct states).
- Device inventory in the snapshot includes app role, platform, app version, registration status and last-seen time.
- Offline sync batch counts by lifecycle state, most recent receive/process timestamps, unresolved conflict count and audit-event activity for the last 24 hours.
- Tenant/status indexes for device, batch and unresolved-conflict monitoring.
- Regression checks for RPC authorization, security-definer configuration, search-path pinning and monitoring indexes.

## Operational guarantees and boundaries
- No client receives a service-role key or device credential hash.
- Health data is limited to owners and managers of the requested restaurant.
- Device presence is a best-effort heartbeat derived from sync activity; it does not prove that a device is currently usable.
- Existing outbox retry, idempotency, conflict resolution and local backup/restore implementations remain authoritative.
- Supabase-hosted backup retention and point-in-time recovery remain platform configuration/operations; this PR does not claim to provision or verify a backup plan.

## Validation
Cloud Database CI applies all migrations and runs pgTAP. Flutter CI, Website Auth and Free Access E2E, Publish Funtastik public pages and Web POS CI run against the pull request as cross-platform regression gates.
