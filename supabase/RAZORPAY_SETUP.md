# Razorpay setup (Test Mode first)

The POS integration uses Razorpay Standard Checkout. The mobile app receives only
the publishable Razorpay Key ID and a server-created Razorpay Order. The Key Secret
and Webhook Secret must remain in Supabase Edge Function secrets.

## Required Edge Function secrets

Set these in the Supabase project before deploying the functions:

- `RAZORPAY_KEY_ID`: Razorpay Test Mode Key ID (later replace with Live Key ID).
- `RAZORPAY_KEY_SECRET`: matching Test Mode Key Secret.
- `RAZORPAY_WEBHOOK_SECRET`: a dedicated webhook signing secret configured for this endpoint.

Never put either secret in Flutter `--dart-define`, APK assets, GitHub source,
SQLite, or terminal secure storage.

## Deploy

Apply migrations, then deploy both functions:

```sh
supabase db push
supabase functions deploy razorpay-payments --no-verify-jwt
supabase functions deploy razorpay-webhook --no-verify-jwt
supabase secrets set RAZORPAY_KEY_ID=... RAZORPAY_KEY_SECRET=... RAZORPAY_WEBHOOK_SECRET=...
```

Configure a Razorpay webhook URL ending in
`/functions/v1/razorpay-webhook`. Subscribe to `payment.captured`, `payment.failed`, `refund.created`,
`refund.processed`, and `refund.failed`. Use the same webhook secret configured above.

## Payment safety

- Each checkout creates a server-side Razorpay Order in INR paise.
- The terminal authenticates with its encrypted, enrolled device credential.
- The server checks active device ownership, membership and POS app entitlement.
- The checkout callback signature is verified on the server using the stored
  Razorpay Order ID and Key Secret.
- The server fetches the payment from Razorpay and requires matching order,
  amount, INR currency and `captured` status before returning success.
- Webhook signatures are checked against the original raw request bytes.
  Event IDs are stored uniquely to make duplicate delivery harmless.
- Cash, counter UPI and card payments continue to use the existing offline flow.

## Refund handling

- Refunds can only be initiated against a server-verified captured payment.
- The database reserves each refund amount under a row lock, so concurrent
  requests cannot refund more than the captured balance.
- Full and partial refunds use integer paise and a unique idempotency key.
- The server sends Razorpay's `X-Refund-Idempotency` header and retries must
  reuse the same key and identical amount/reason payload.
- Ambiguous provider outcomes remain reserved as pending; they are not released
  for another refund until reconciliation confirms the final state.
- `refund.created`, `refund.processed`, and `refund.failed` webhooks update the
  refund ledger. The payment intent becomes fully refunded only after processed
  refund amounts reach the captured amount.

The Billing POS exposes full and partial Razorpay refunds, persists each attempt in the local refund ledger, and reconciles webhook-confirmed status when an owner or manager opens Order Details. Pending attempts are checked against the refund ledger; a new attempt is offered only after a definitive failure.

The Edge Function currently rejects non-Test Mode Key IDs. Do not remove this guard or configure Live credentials as part of this test plan. Master and Billing terminals are the only app roles permitted to create/verify payments or initiate/check refunds.


## Test Mode acceptance run

Run this only with a Razorpay account in Test Mode and a paired Master/Billing test terminal:

1. Confirm the deployed `razorpay-payments` and `razorpay-webhook` functions have the Test Mode Key ID, matching Key Secret, and dedicated webhook secret configured in Supabase secrets.
2. Confirm the webhook subscribes to `payment.captured`, `payment.failed`, `refund.created`, `refund.processed`, and `refund.failed`.
3. Place a test order and pay through Razorpay Standard Checkout. Verify the server confirms the captured amount, INR currency, Razorpay Order ID, and signature before the POS marks the payment captured.
4. Reopen the order and confirm the local payment/refund ledger matches the server intent.
5. Submit a partial test refund. Confirm the amount is reserved locally and on the server, then verify the webhook updates the refund ledger.
6. Reopen Order Details while the refund is pending; confirm the POS performs a status lookup, updates SQLite when the server state changes, and does not submit a second refund.
7. Replay the same webhook event and deliver an older `refund.created` event after a terminal event; confirm neither duplicates the refund nor downgrades `processed` / `failed` status.
8. Test a definitive failed refund and verify a retry requires a fresh attempt with explicit amount/reason review. Test duplicate requests, concurrent refund attempts, and over-refund rejection.
9. Confirm Waiter and Kitchen credentials receive `billing_terminal_required` for payment creation/verification and refund operations.

A successful CI run validates repository tests only; it does not prove a live Razorpay Test Mode transaction or webhook delivery. Record the test transaction IDs and outcomes separately. Keep Live Mode disabled until the owner explicitly approves a separate release change.
