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

The backend refund action is available to authenticated paired terminals. The
Billing UI still needs to expose this action and persist its result in the local
refund/payment ledger before live transactions are enabled.
