# PR9 — Delivery Integrations, AI Business Assistant and Production Monitoring

## Existing capabilities verified in main
- Delivery and Hotel Channel Manager already share the `integration_engine_*` registry, encrypted credential vault, inbox/outbox, retries, circuit breakers, activity logs and reconciliation ledger.
- Delivery provider credentials are encrypted server-side by `integration-engine-admin`; Swiggy/Zomato live activation remains gated.
- Delivery dead-letter replay is owner/manager-only and audited.
- Marketplace webhook ingress is signed and idempotent after provider payload normalization; provider-specific live acceptance depends on partner contract access.
- AI owner snapshots and the assistant Edge Function already enforce restaurant owner/manager access and tenant-scoped facts. Forecasts and menu contribution are explicitly estimates.
- This PR adds production diagnostic ingestion, Flutter/browser error capture and an owner/manager health snapshot combining diagnostic and integration queue health.

## Monitoring added
- Authenticated Edge Function accepts privacy-filtered diagnostic events; tenant submissions require active restaurant membership.
- Diagnostic rows are RLS protected and visible only to restaurant owners/managers. Anonymous writes and client direct inserts are denied.
- Browser listener captures uncaught JavaScript errors and unhandled promise rejections. Flutter installs framework/platform error handlers. Telemetry is best-effort and cannot block POS operations.
- Payload excludes raw stack traces, credentials and tokens. Message redaction removes common email/phone/bearer patterns; metadata is an explicit allowlist.
- Owner/manager health RPC summarizes errors by source, top fingerprints, integration connection states, pending/dead-letter queues and open circuit breakers over a bounded 1–168 hour window.

## Deployment and operational boundaries
- GitHub merge adds source and migration; it does not deploy Supabase Edge Functions or apply migrations unless the repository's deployment workflow is configured and successful.
- Android/Flutter capture is installed at startup after Supabase initialization. It sends authenticated, app-version-tagged diagnostics. The current app version is the repository's declared `0.1.0`; release automation should replace this with build metadata.
- Database size, storage usage, query latency, Edge Function invocation metrics and alert delivery require Supabase project-level monitoring/alert configuration. These cannot be truthfully asserted as live from repository CI. `ops/health.sql` remains the read-only database health probe.
- No live Swiggy/Zomato certification, production marketplace order acceptance, provider settlement, OTA credentials, or production AI key is inferred. These depend on provider approvals and project secrets.
- AI service failure is surfaced as a bounded error response; existing snapshot remains usable without the model provider.

## Required production configuration
1. Deploy `production-telemetry` and apply the PR9 migration.
2. Configure project monitoring/alerts for Edge Function failures, database CPU/storage/connections, and sync/integration dead-letter thresholds.
3. Set the app build version through release metadata before production builds.
4. Run an authenticated test event and verify it appears only in the matching restaurant health snapshot.
5. Confirm alerts using the actual Supabase project and delivery channel before calling monitoring operationally complete.
