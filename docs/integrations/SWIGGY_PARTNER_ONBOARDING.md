# Swiggy official POS integration — partner onboarding

## Current implementation status
Funtastik now has a Swiggy adapter boundary, canonical order normalizer, item/variant/modifier mapping support, shared idempotent webhook/order-import pipeline, existing Billing POS and Kitchen KOT lifecycle integration, provider status outbox, and shared settlement ingestion. This is not live Swiggy connectivity.

## Required from Swiggy
Obtain directly from Swiggy's authorized restaurant/POS integration team:
1. Written partner approval and restaurant/outlet account references.
2. Current official API specification, version, supported operations, rate limits and certification requirements.
3. Approved authentication grant, token issuance/refresh and rotation rules, sandbox credentials and production credentials.
4. Webhook registration, event catalogue, signature algorithm/header, timestamp/replay rules and retry policy.
5. Sandbox account, sample menu/order/status/cancellation payloads and settlement samples.
6. Supported acceptance/rejection, item availability, preparation/ready, cancellation/refund and delivery-status operations.
7. Settlement schema including settlement IDs, fees/commission, taxes, deductions and reporting cadence.

## Configuration after receiving the contract
- Implement the server-side authorized transport using only operation names, request/response schemas and URLs from Swiggy's approved specification.
- Configure webhook verification using the exact official signature contract. Do not assume the existing shared HMAC mechanism matches Swiggy.
- Configure the field map from Swiggy-provided payload fixtures. The adapter refuses to guess field names.
- Map every provider item, variant and modifier/add-on to restaurant-owned Funtastik menu entities; unmapped items fail closed.
- Verify availability, order lifecycle, cancellation/refund and delivery-status capabilities in sandbox.
- Import validated settlement records through the existing shared ingest_delivery_settlement finance function.

## Production activation gate
The delivery_swiggy_onboarding record must contain partner approval, official specification/version, sandbox verification, production credential verification and webhook-contract verification. The delivery connection must also have credentials_configured and an external account reference. A database trigger blocks live_enabled=true until these requirements are met.

## Security
Keep access/refresh tokens and webhook secrets in server-side secret storage only. Never expose them to the browser or restaurant-readable tables. Preserve restaurant/connection scoping on all mappings and events. Use provider event IDs and provider order IDs for idempotency. Sandbox verification and production approval are separate states.

## Explicit dependencies
Without Swiggy's official partner contract, credentials and sandbox, the production authentication exchange, endpoint calls, exact webhook signature validation, provider payload mapping, and supported status/refund/settlement calls cannot be certified. No endpoint, OAuth flow, event schema or signature convention has been fabricated in this PR.
