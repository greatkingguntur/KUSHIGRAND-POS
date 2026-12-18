# PR10 — Delivery Integrations

## Shared architecture
This PR extends the existing `integration_engine_*` registry, encrypted credential vault, inbox/outbox, retry scheduler, circuit breaker, activity log and reconciliation ledger. Hotel Channel Manager and Delivery Management continue to use the same engine; no parallel queue or credential store is introduced.

## Delivery provider lifecycle
- Swiggy and Zomato connections are created as pending and remain non-live until authorized partner onboarding, approved credentials, provider-specific webhook configuration and contract verification are complete.
- Partner credentials are submitted to the `integration-engine-admin` Edge Function and encrypted server-side with AES-256-GCM. The browser never reads credential ciphertext.
- Owner/manager console shows connection state, inbox/outbox counts, dead letters and recent engine activity.
- Signed webhook ingress and provider event idempotency remain handled by `marketplace-webhook` and the shared inbox.
- Delivery order import requires complete menu/variant mappings and server-side total validation; duplicate provider order IDs are deduplicated.
- Menu and availability changes and order status acknowledgements use the existing capability-gated outbox paths. A provider capability must be verified before it is advertised as supported.
- Dead-letter events can be manually requeued by an owner/manager only while the associated shared connection is active. Replays are audited and retain tenant scoping.

## Production readiness boundary
This repository implementation does not confer Swiggy or Zomato partner authorization. No production handshake, live order ingestion, menu publication, status push or settlement API is claimed as verified. Live mode must remain disabled until the partner grants API access, credentials and webhook signing details are installed securely, and the provider-specific adapter is tested against the approved sandbox/production contract.

Settlement reconciliation uses the existing normalized marketplace settlement ledger. Imported partner statements must be normalized according to the actual provider statement schema; manual review remains available for unmatched orders and variances.

## Operations
Set the Supabase Edge Function secret `INTEGRATION_CREDENTIALS_ENCRYPTION_KEY` to a base64-encoded 32-byte key before saving credentials. Configure provider webhook secrets and deployment secrets only after partner access is approved. Never commit credentials or secrets to the repository.
