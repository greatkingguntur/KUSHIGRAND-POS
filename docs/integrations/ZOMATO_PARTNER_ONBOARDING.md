# Zomato official POS integration — partner onboarding

## Official eligibility and process
Zomato's POS Developer Platform currently publishes a prerequisite of at least 50 onboarded restaurants OR 10,000 monthly orders; Zomato makes the final eligibility decision. It also requires 100% critical feature parity, a dedicated 24x7 escalation channel with under-10-minute response turnaround, and overall uptime above 99.999%. Confirm these requirements with Zomato before submitting; do not represent Funtastik as eligible without evidence.

The official process is: submit the Getting Started and Vendor Onboarding forms; obtain a Zomato point of contact and POS ID; configure webhook URLs and headers; obtain API keys; sign the NDA; complete mock development and sandbox integration; run end-to-end tests against Zomato's configured environment; demonstrate critical features; execute the legal agreement; then complete the controlled two-restaurant pilot before scaling.

Official contacts listed in Zomato's integration onboarding material include pos-partnership@zomato.com. Confirm the current contact and submission workflow on the official developer portal.

## Current implementation status
DM-PR5 adds a Zomato-specific adapter boundary and canonical order normalizer for menu item IDs, variants, add-ons/modifiers, quantities and paise values. It records partner onboarding evidence and blocks production live enablement until partner approval, vendor onboarding acceptance, NDA, official API specification, sandbox verification, production credentials, webhook contract verification, feature demo, legal agreement and pilot acceptance are recorded.

The existing shared marketplace pipeline supplies tenant-scoped item mappings, duplicate event/order protection, order import, Billing/Kitchen delivery lifecycle, status outbox, retry/dead-letter primitives and settlement ingestion. This PR does not assert live Zomato connectivity.

## Required from Zomato
1. Written POS vendor approval, assigned POC and POS ID.
2. Current official API specification/version and critical feature checklist.
3. Approved authentication, API key issuance/rotation and production credentials.
4. Exact webhook registration, event list, signature headers/algorithm, timestamp/replay rules and retry contract.
5. Sandbox store/account, sample menu/order/status/cancellation/refund and settlement fixtures.
6. Supported API operations and schemas for menu, availability, accept/reject, preparation/ready, cancellation/refund, rider and delivery state.
7. Commercial terms, settlement/commission/deduction schema and legal agreement.
8. Confirmation of eligibility, 24x7 escalation channel, uptime and support commitments.

## Configuration after receiving the contract
- Implement authorized transport using only operations, URLs and schemas from Zomato's approved specification.
- Implement webhook verification against the exact official signature contract. The verifier is an explicit interface until Zomato supplies the contract; do not assume a generic HMAC header is correct.
- Configure payload field maps from Zomato-provided fixtures. Unmapped menu products, variants or modifiers must fail closed.
- Import only verified, idempotent events through the existing tenant-scoped marketplace order pipeline.
- Validate Billing POS and Kitchen KOT lifecycle, status acknowledgements, cancellation/refund capabilities, rider updates and settlement ingestion in Zomato sandbox.

## Production activation gate
The `delivery_zomato_onboarding` record must contain all approval, onboarding, NDA, spec, sandbox, credential, webhook, demo, legal and pilot evidence. The connection must also have credentials configured and a Zomato external account reference. A database trigger blocks `live_enabled=true` until these requirements are met.

## Security and dependency
Keep API keys, tokens and webhook secrets in server-side encrypted secret storage only. Never expose credentials to browser code or restaurant-readable tables. Preserve restaurant/connection scoping on every event, mapping and order. Do not activate production or claim live integration until Zomato authorizes Funtastik and provides the required partner contract, sandbox and credentials.
