# PR4 — Delivery, shared integration engine, AI and final release verification

## Existing platform capabilities included in this release audit

- Delivery workspace: order dashboard, rider dispatch, customer tracking, status updates, notifications, payment ledger, settlement reconciliation and performance metrics.
- Shared integration engine: hotel channel and delivery connections share tenant-scoped connection records, encrypted credential storage, inbox/outbox queues, idempotency keys, retry/backoff, circuit breakers, activity logs and reconciliation records.
- Reporting: restaurant reporting and delivery/hotel operational reporting surfaces.
- AI Business Assistant: owner/manager-authenticated tenant-scoped snapshots, sales baseline, menu contribution estimates, low-stock signals and anomaly candidates. AI answers are constrained to the verified snapshot and must disclose missing data.
- Swiggy/Zomato adapters: canonical payload normalizers and partner-readiness gates. Production calls must not be enabled until the official partner contract, approved credentials, sandbox certification and webhook contract are supplied.

## PR4 hardening change

Marketplace webhook signature verification now decrypts the webhook secret from the shared integration engine credential record for the exact restaurant + connection. It no longer relies on process-wide `SWIGGY_WEBHOOK_SECRET` / `ZOMATO_WEBHOOK_SECRET` variables. This prevents a shared global secret from being used across tenant connections and aligns delivery webhook verification with the encrypted credential model used by hotel channel connections.

## Release verification matrix

| Area | Automated gate | Production acceptance still required |
|---|---|---|
| Database / tenant isolation | Cloud Database CI | Verify real tenant roles and data boundaries in a controlled staging tenant |
| Android | Flutter CI | Device-level offline, sync recovery and screen parity walkthrough |
| Website authentication | Website Auth and Free Access E2E | Confirm production OAuth redirect and tenant membership |
| Public site | Publish Funtastik public pages | Verify deployed pages and cache refresh |
| Web POS | Web POS CI | End-to-end order, inventory, payment and settlement reconciliation |
| Delivery partners | Adapter and webhook checks | Swiggy/Zomato partner approval, official specs, credentials and sandbox certification |
| AI | Snapshot/permission checks | Configure `OPENAI_API_KEY`; verify owner questions against tenant data and review output quality |

## Safety and scope

- No Swiggy/Zomato production connection is claimed or auto-enabled by this change.
- No partner API payload or endpoint is guessed. The adapters remain gated until the provider's approved specification is available.
- AI forecasts are directional baselines, not guaranteed predictions. Recipe contribution is estimated contribution, not net profit.
- Passing CI does not replace production tenant-isolation, payment-provider, offline-recovery or partner-certification acceptance.
