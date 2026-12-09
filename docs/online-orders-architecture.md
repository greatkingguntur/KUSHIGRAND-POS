# Funtastik Web POS — Online Orders

## Product scope
A dedicated Web POS module for aggregated Swiggy and Zomato orders, initially connected through an approved multi-channel partner. The first partner candidate is UrbanPiper, subject to commercial onboarding, API approval and sandbox access.

## Non-negotiable boundaries
- Web POS and Supabase changes only. Do not modify Flutter, Android, SQLite or LAN-sync code.
- Funtastik does not collect marketplace payments. Record platform payment mode and settlement data for restaurant reconciliation only.
- Do not store partner credentials in browser code, source control, or plaintext database columns. Use server-side secret storage or an approved credential vault.
- Never invent partner endpoints, credentials, signatures or capabilities. Implement a provider adapter only against approved partner documentation.
- Preserve the existing restaurant tenant model and RLS. All order and event access must be restaurant-scoped.
- Idempotency is mandatory for inbound orders, inbound events, outbound status changes and KOT creation.

## Target architecture
1. Marketplace channel (Swiggy or Zomato).
2. Approved aggregator partner (initial candidate UrbanPiper).
3. Supabase Edge Function webhook receiver: authenticate/signature-verify before accepting payloads, enforce payload limits, persist durable event, acknowledge only after durable persistence.
4. Provider adapter: translate approved partner payloads and status semantics into Funtastik's canonical order model.
5. Supabase PostgreSQL: connections, outlet mapping, canonical orders, item snapshots, immutable event log and retryable outbox.
6. Web POS Online Orders UI: live queue, filters, order details, accept/reject and supported status controls.
7. Kitchen POS: create exactly one KOT for each accepted external order and route items through existing station workflow.
8. Reconciliation: report gross, discounts, taxes, platform charges and settlement amounts separately; never treat platform gross as cash received by the restaurant.

## Canonical lifecycle
received -> accepted -> preparing -> ready -> picked_up -> completed
Exceptional branches: rejected, cancelled, failed. Platform-specific transitions must be capability-checked by the adapter. Never assume every channel supports every transition.

## PR sequence and acceptance criteria
- PR 1 — Database foundation: tenant-scoped connection, order, item, event and outbox tables; constraints, indexes and RLS; no plaintext secrets.
- PR 2 — Web module shell: dedicated Online Orders route/navigation and responsive queue/detail states; no fabricated live data.
- PR 3 — Secure ingestion: partner webhook receiver with signature verification, event persistence, replay protection, idempotent normalization and dead-letter handling. Must use actual approved partner docs.
- PR 4 — Kitchen handoff: one KOT per accepted order, restaurant-scoped and idempotent; no duplicate tickets on webhook retries.
- PR 5 — Outbound status adapter: accepted/rejected/ready/pickup updates only where partner capabilities permit; retry outbox and audit history.
- PR 6 — Menu/outlet mapping: outlet onboarding, external item/variant/add-on mapping, stock/availability sync and mismatch reporting.
- PR 7 — Reconciliation and production hardening: commissions, discounts, tax, settlement, cancellation/refund handling, monitoring, rate limits and operational runbook.

## Required test matrix
Duplicate delivery; replayed event; invalid signature; wrong restaurant/outlet; malformed/oversized payload; out-of-order status; unavailable menu item; variant/add-on mapping mismatch; partner timeout; retry exhaustion; kitchen offline; repeated KOT delivery; cancellation after acceptance; partial refund; multi-outlet and cross-tenant access attempts.

## Partner onboarding gate
Before implementing a production partner adapter, obtain POS-vendor approval, sandbox credentials, current webhook signature rules, event schemas, outlet linking process, menu APIs, order state transition capabilities, rate limits, commercial terms, SLA and production certification requirements. Until then, only provider-independent schema/UI work and clearly labelled local fixtures are allowed.
