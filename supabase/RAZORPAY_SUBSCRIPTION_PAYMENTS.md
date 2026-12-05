# Razorpay UPI subscription payments

## Flow
- The signed-in, email-verified restaurant owner loads active plans and their owned restaurants.
- The backend calculates the INR amount from the active plan. The browser cannot supply or override the price.
- The backend creates a Razorpay order. Checkout displays UPI only (UPI Intent/QR where supported).
- The browser success handler sends the order, payment and signature to the backend. The backend verifies the HMAC using the server-held key secret, fetches the payment from Razorpay, and requires `captured`, matching order, amount and INR currency.
- A verified payment activates/renews the subscription in a single database transaction. A signed `payment.captured` webhook provides recovery if the browser closes or callback fails.
- The payment receipt is immediately recorded as verified for entitlement purposes, while `review_status=pending` remains for Super Admin post-payment review. Super Admin can list receipts and mark them reviewed or flagged through `review-subscription-payments`; review does not gate activation.

## Supabase secrets
Set these in the Supabase project Edge Function secrets (never in website JavaScript or Git):
- `RAZORPAY_KEY_ID`: Razorpay test or live Key ID.
- `RAZORPAY_KEY_SECRET`: matching server-side Key Secret.
- `RAZORPAY_SUBSCRIPTION_WEBHOOK_SECRET`: webhook signing secret configured for the subscription webhook endpoint.
- Existing `SUPABASE_URL`, `SUPABASE_ANON_KEY`, and `SUPABASE_SERVICE_ROLE_KEY` are required by the Edge Functions. The service-role key remains server-side only.

Deploy:
```sh
supabase db push
supabase functions deploy razorpay-subscriptions
supabase functions deploy razorpay-subscription-webhook
supabase functions deploy review-subscription-payments
``

Configure a Razorpay webhook pointing to:
`https://<project-ref>.supabase.co/functions/v1/razorpay-subscription-webhook`
Enable `payment.captured`. Use the exact same webhook secret in `RAZORPAY_SUBSCRIPTION_WEBHOOK_SECRET`. Keep payment capture enabled in Razorpay so activation is based on captured funds, not merely authorization.

## Before accepting live payments
- Configure non-zero monthly and annual INR prices and enabled POS apps in Super Admin plan management.
- Use Razorpay test keys and complete UPI test-mode verification first.
- Then replace with live keys and set the live webhook secret in Supabase secrets.
- Confirm the merchant account is approved for UPI and that UPI Intent/QR is enabled.
- Confirm tax/invoice requirements and plan pricing with the business before production launch.

The payment implementation does not invent plan prices. If the selected plan has a zero price, checkout is blocked.
