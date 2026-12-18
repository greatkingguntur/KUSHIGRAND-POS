# PR8 — Self-Service Kiosk

## Existing customer kiosk flow retained and surfaced
The Flutter kiosk already provides a dedicated customer surface with menu categories, item images where configured, modifier/add-on selection, variants supported by menu modifiers, cart review, dine-in/takeaway selection, order submission, globally sequenced customer tokens, kitchen status tracking, and receipt printing. Existing kitchen ticket synchronization and kiosk terminal heartbeat/maintenance controls are reused.

## Added in this PR
- A More > Self-Service Kiosk workspace for owners/managers.
- Registered terminal status, outlet, last-seen time, order count, sales, failed checkout and abandoned session metrics.
- Outlet-level enable/disable and maintenance controls through the existing owner/manager RPC.
- Secure date-range kiosk sales report grouped by business day, including gross sales, collected payments and unpaid orders.
- Reporting RPC enforces restaurant role access and a bounded date range; no direct anonymous access.

## Payment and deployment prerequisites
- The current kiosk checkout intentionally supports pay-at-counter/cash-at-counter preferences; it does not claim to collect cashless payment.
- The existing Razorpay edge function handles direct-delivery orders, not restaurant kiosk orders. Reusing it for kiosk payments would record funds against the wrong order ledger. A dedicated restaurant-order Razorpay integration and configured Razorpay account/webhook credentials are required before cashless checkout can be enabled.
- Kiosk customer ordering requires the kiosk device to be enrolled/authenticated to its restaurant. Public anonymous kiosk ordering is not enabled.
- Images display when the restaurant menu has image assets configured.
