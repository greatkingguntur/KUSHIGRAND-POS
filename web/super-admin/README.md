# Funtastik Super Admin portal

A lightweight, static browser console for the existing protected Supabase Edge Functions. It adds no backend service and requires no paid hosting by itself.

## Setup

1. Apply the repository Supabase migrations and deploy the Edge Functions used by the console:
   - `super-admin-overview`
   - `super-admin-restaurants`
   - `manage-restaurant`
   - `manage-subscription-plan`
   - `manage-restaurant-subscription`
2. Create the Super Admin auth user in the Supabase project, then provision that user's UUID in `public.platform_admins` through a trusted operator/service-role process. Never put a service-role key in this portal, a browser bundle, or source control.
3. Serve this directory as static files (for example, from a local development server). Open `index.html`, enter the Supabase project URL and publishable anon key, then request an email OTP and verify it to sign in.
4. The portal stores the project URL and publishable key in that browser's local storage. Super Admins sign in using a one-time email code (passwordless OTP); password login is not used. The email must belong to an existing Supabase Auth user whose UUID has an active row in `public.platform_admins`. OTP verification alone is not authorization: the portal calls the protected `super-admin-overview` function before opening the console, and every protected Edge Function independently checks active platform-admin membership. Set up and test Supabase Auth email/SMTP delivery and configure appropriate OTP expiry and rate limits before launch. Use a private, trusted administrator device and sign out when finished.

## Included workflows

- Dashboard metrics.
- Searchable, paginated restaurant directory with pending approval, suspend and reactivate actions.
- Create/edit subscription plans with validated app bundles (Master, Billing, Waiter, Kitchen), prices in INR, trial days, device and staff limits.
- Assign a plan and administrative subscription state to a restaurant; view assigned app entitlements and expiry dates.

## Security boundaries

- The browser receives only the publishable/anon key and the signed-in user's session. The service-role key remains server-side in Edge Function secrets.
- Every operation is delegated to the existing Edge Functions, which authenticate the user and check active `platform_admins` membership before using service-role access.
- This portal does not create a Super Admin account, charge customers, activate Razorpay, or provision cloud infrastructure.
- Subscription assignment is an administrative record, not payment collection. No live payments are performed.
- Do not publish this console on a public domain without first reviewing browser access policy, Supabase Auth redirect settings, CORS, rate limits and operational controls.

## Current limitations

- The current Edge Function directory response is limited to 100 restaurants for the assignment dropdown; the restaurant table itself is paginated.
- Device limits are displayed/configured at plan level, but this portal does not yet provide a device inventory/limit override workflow.
- Audit history is written by backend RPCs but is not yet displayed in the portal.
- No hosted Supabase project has been provisioned by this change. This UI cannot authenticate or load real data until the backend is deployed and configured.
