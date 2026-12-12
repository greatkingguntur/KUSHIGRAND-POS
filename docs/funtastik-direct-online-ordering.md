# Funtastik Direct Online Ordering

## Customer link

The customer storefront is `BalajiProduct/direct-order.html?restaurant=<restaurant-uuid>`.
Restaurant owners should share only the URL generated in Delivery Management → Funtastik Direct.
The public storefront never receives a service-role key or payment secret.

## Checkout and order flow

1. `get_direct_order_menu` returns the selected restaurant's active menu, categories, option groups and active delivery zones.
2. `create_direct_order` validates the restaurant, service PIN code, zone, current menu availability, variant/add-on group limits, prices, tax rates, minimum order and delivery charge on the database server.
3. The RPC writes a tenant-scoped `delivery_orders` row and item customization snapshots. A unique restaurant/idempotency key prevents duplicate orders.
4. COD orders await restaurant acceptance. Online orders also await verified Razorpay capture before the restaurant should accept them.
5. Existing `accept_delivery_order` performs the atomic Billing POS and Kitchen KOT handoff. It retains its existing idempotency keys and KOT item customization projection.
6. `get_direct_order_tracking` returns a limited status/item projection only when the customer presents the high-entropy tracking token. The database stores only its SHA-256 hash.

## Edge Function secrets

Deploy `direct-order-payments` and configure these Supabase Edge Function secrets:

- `RAZORPAY_KEY_ID`
- `RAZORPAY_KEY_SECRET`
- `RAZORPAY_WEBHOOK_SECRET`
- `SUPABASE_URL` and `SUPABASE_SERVICE_ROLE_KEY` (provided by the Supabase Edge runtime)

Register a Razorpay webhook for `payment.captured` at:
`https://<project-ref>.supabase.co/functions/v1/direct-order-payments`

The webhook signature is verified over the raw request body. The Edge Function independently fetches the payment from Razorpay and checks provider order ID, INR currency, captured state and exact amount before writing the existing delivery payment ledger. Never verify payment from browser-provided status or signature alone.

## Important operational gates

- Create and activate at least one delivery zone for the restaurant.
- Menu items must be marked available; variants/add-ons must belong to active option groups.
- Live Razorpay checkout remains unavailable until the secrets and webhook are configured.
- COD orders are not marked paid at order placement.
- A restaurant user must accept an order before the existing Billing POS/Kitchen POS handoff creates its POS order and KOT.
- Refund initiation still uses the existing owner/manager refund ledger and a provider-confirmed refund; do not mark a refund processed from the browser.
- Delivery zones currently provide PIN-code coverage. Address geocoding/routing is not inferred from the customer-entered address.
