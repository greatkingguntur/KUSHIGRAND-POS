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
`/functions/v1/razorpay-webhook`. Subscribe to `payment.captured` and
`payment.failed`. Use the same webhook secret configured above.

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

## Rollout limitations

This first gateway slice creates and verifies online payments and records
verified provider events. It does not yet initiate or reconcile Razorpay refunds,
and the Billing checkout UI must call the gateway service and then persist the
verified result in the local payment ledger. Do not enable live transactions
until end-to-end test-mode checkout, webhook delivery and refund reconciliation
are completed.
