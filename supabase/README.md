# Supabase development foundation

This folder contains PostgreSQL migrations for Funtastik's online-first cloud architecture.

## Current scope
- Tenant/restaurant records, owner memberships and POS device registry.
- Audit events, durable sync receipts and cloud change feed.
- RLS and server-side membership/role checks.
- Platform Super Admin allowlist, dashboard metrics, paginated restaurant directory, restaurant controls, subscription plan management, restaurant-level subscription plans and app bundles, paid trial activation, payment receipt ledger and platform audit ledger.
- Explicit app entitlements in each subscription plan. Super Admin plan features must include an `enabled_apps` array containing one or more of `master`, `billing`, `waiter`, and `kitchen`. Missing entitlements deny terminal registration, activation, sync ingestion and change-feed reads. Billing can be subscribed to and activated without Master; Waiter and Kitchen still require an active Master.

## Super Admin security
- Platform administrators are explicit rows in `platform_admins`; restaurant-owner registration never grants platform access.
- Provision the first Super Admin out-of-band using a trusted operator/service-role process after the account exists in Supabase Auth. Never expose service-role credentials in Flutter or the browser.
- Platform tables have RLS enabled and no client policies. Browser clients must call authenticated Edge Functions; those functions verify the caller against `platform_admins` before using server-side access.
- The migration does not create a default Super Admin account or password.
- Restaurant-level subscription: one plan and app-entitlement bundle applies to the restaurant and its enrolled terminals. A paid trial requires a configured positive fee, exact amount match and a manually verified payment reference; the database records the receipt, verifier and audit event. Free trial bootstrap is disabled. Automated payment gateway collection/webhooks remain a later integration; manual verification is not gateway settlement.

## Local development
Install Supabase CLI and a local container runtime, then run:
```bash
supabase start
supabase db reset
supabase test db
```
No hosted Supabase project or paid plan is required for local development. Check container-runtime licensing for your use case.

Never commit `.env`, access tokens, database passwords, service-role keys or payment secrets. Do not place service-role keys in any POS app.

## Current security boundaries
- Restaurant members access only their active tenant through guarded policies/RPCs.
- Only owner/manager members can activate POS devices.
- Trusted Edge Functions validate user, restaurant and device before sync ingestion or change-feed reads; the database RPCs also recheck the device app role against the current subscription entitlement.
- Cloud sync is not yet wired into Flutter; SQLite and LAN sync remain operational.
- Super Admin browser UI supports plan pricing, paid-trial fee/duration and audited manual paid-trial activation. Management Edge Functions must be deployed only after hosted Supabase and secure Super Admin identity are configured.
- Device credentials are server-issued and hashed at rest. Native sync clients are not yet integrated with these credentials.
- App entitlement enforcement applies to cloud POS device enrollment, activation, sync ingestion and change-feed reads. It does not yet gate offline/local SQLite access before cloud identity integration.


## Initial trusted sync API details

The `sync-batch` Edge Function accepts authenticated batches of up to 50 operations. It verifies the caller's active restaurant membership and selected active POS device, limits each JSON payload to 64 KiB, and sends each operation to the transactional `ingest_sync_operation` RPC. The RPC writes the idempotency receipt and durable change-feed event atomically. Replays with the same key and identical operation return `duplicate`; reusing a key for different content is rejected. Only the server-side service role can execute the ingestion RPC.

An owner or manager can activate a pending device using the guarded `activate_pos_device` RPC. This is administrative activation, not yet a cryptographic device identity or unattended device credential. Device-specific credential issuance/rotation, change-feed download, Flutter integration and business-domain event handlers remain follow-up work. Do not treat this API as production-ready until tenant-isolation integration tests pass.
