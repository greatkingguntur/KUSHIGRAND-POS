# Purchase enquiry email setup

The owner onboarding page submits callback requests to the authenticated Supabase Edge Function `purchase-enquiry`. The function verifies the signed-in, email-confirmed owner with Supabase Auth and sends the enquiry to `support@funtastikpos.co.in` using Resend. Resend credentials are server-side only.

## Required Supabase secrets

Set these secrets in the Funtastik POS Supabase project:

- `RESEND_API_KEY`: a Resend API key permitted to send from the verified Funtastik domain.
- `RESEND_FROM_EMAIL`: `Funtastik POS <support@funtastikpos.co.in>` (optional; this is the default).

Do not put either value in `BalajiProduct/supabase-config.js`, HTML, JavaScript, or Git.

## Deploy

From the repository root, after linking the Supabase CLI to project `fviuwzfjaajlcpmucoct`:

```bash
supabase secrets set RESEND_API_KEY=YOUR_RESEND_API_KEY
supabase secrets set RESEND_FROM_EMAIL="Funtastik POS <support@funtastikpos.co.in>"
supabase functions deploy purchase-enquiry --no-verify-jwt
```

The function performs its own bearer-token verification using `auth.getUser()` and requires a verified owner session. Do not remove that check. The browser only invokes the function after sign-in.

## Email contents

The support notification includes owner name/email, callback mobile number, restaurant, city/state, outlet and terminal counts, plan scope, billing preference, requested POS products, optional GSTIN, notes, consent, and owner UUID. It does not activate a subscription or grant POS access. Support must verify the request and the paid entitlement must be activated through the existing subscription/payment flow.

## Test

1. Sign up or log in with a verified owner account.
2. Create the restaurant profile (existing profiles should not be recreated).
3. Complete the purchase-plan callback form.
4. Confirm the success message and check the support inbox and Resend email logs.
5. Confirm that an unauthenticated request is rejected and a request without callback consent/products is rejected.
