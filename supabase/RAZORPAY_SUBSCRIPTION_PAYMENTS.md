# Funtastik POS pricing and Razorpay subscription payments

## Published restaurant pricing

Prices are per restaurant outlet and exclude applicable taxes.

| Plan | Monthly | Annual | Paid trial |
|---|---:|---:|---:|
| Starter | ₹599 | ₹5,990 | ₹99 / 7 days |
| Growth | ₹899 | ₹8,990 | ₹99 / 7 days |
| Professional | ₹1,399 | ₹13,990 | ₹99 / 7 days |
| Enterprise | Custom | Custom | By agreement |

Annual billing is priced at ten monthly payments, equivalent to two months free. There is no free plan. Enterprise is quoted separately.

## Plan entitlements

- Starter: Master POS, Billing POS and Kitchen POS (basic KOT); up to 2 devices and 5 staff.
- Growth: all Starter apps plus Waiter POS, table/floor management, advanced KDS/KOT, inventory/stock, refunds and payment reconciliation; up to 5 devices and 15 staff.
- Professional: all Growth apps plus advanced inventory, recipes/purchases, reservations, customer management, advanced analytics, staff permissions, audit history and priority support; up to 10 devices and 30 staff.
- Enterprise: custom multi-outlet, integration, device/staff and onboarding scope.

## Checkout behavior

The backend calculates the amount from the active plan; browser-supplied prices are never trusted. Monthly, annual and one-time paid-trial orders are verified against the Razorpay signature and a server-side payment fetch. A paid trial activates a 7-day trialing subscription only after a captured ₹99 payment. The paid trial is limited to one verified trial per restaurant. Razorpay Checkout displays the payment methods enabled for the merchant account; no UPI-only display override is applied.

## Supabase secrets and deployment

Set these in Supabase Edge Function secrets (never in website JavaScript or Git):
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
```

Configure a Razorpay webhook pointing to:
`https://<project-ref>.supabase.co/functions/v1/razorpay-subscription-webhook`
Enable `payment.captured` and use the exact same webhook secret in `RAZORPAY_SUBSCRIPTION_WEBHOOK_SECRET`. Keep payment capture enabled.

## Before accepting live payments

- Apply the pricing seed migration and verify the three active plans and app entitlements in Supabase.
- Use Razorpay test keys and complete paid-trial, monthly and annual test payments first.
- Then use approved live credentials and configure the live webhook secret in Supabase Edge Function secrets.
- Confirm the merchant account is approved for the enabled payment methods.
- Confirm tax/invoice requirements before launch.
