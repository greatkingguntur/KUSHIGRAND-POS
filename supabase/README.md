# Supabase development foundation

This folder contains PostgreSQL migrations for Funtastik's online-first cloud architecture.

## Current scope
- Tenant/restaurant records, owner memberships and POS device registry.
- Audit events, durable sync receipts and cloud change feed.
- RLS and server-side membership/role checks.
- Platform Super Admin allowlist, dashboard metrics, paginated restaurant directory, restaurant controls, subscription plan management, restaurant subscription overrides, trial bootstrap and platform audit ledger.
- Explicit app entitlements in each subscription plan. Super Admin plan features must include an `enabled_apps` array containing one or more of `master`, `billing`, `waiter`, and `kitchen`. Missing entitlements deny terminal registration, activation, sync ingestion and change-feed reads. Billing can be subscribed to and activated without Master; Waiter and Kitchen still require an active Master.

## Super Admin security
- Platform administrators are explicit rows in `platform_admins`; restaurant-owner registration never grants platform access.
- Provision the first Super Admin out-of-band using a trusted operator/service-role process after the account exists in Supabase Auth. Never expose service-role credentials in Flutter or the browser.
- Platform tables have RLS enabled and no client policies. Browser clients must call authenticated Edge Functions; those functions verify the caller against `platform_admins` before using server-side access.
- The migration does not create a default Super Admin account or password.
- Trial bootstrap is service-role-only and idempotent. Payment collection remains disabled until launch approval.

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
- Super Admin browser UI and owner onboarding remain subsequent implementation steps. Management Edge Functions are available for dashboard, directory, plan and subscription operations; deploy only after hosted Supabase and secure Super Admin identity are configured.
- Device credentials are server-issued and hashed at rest. Native sync clients are not yet integrated with these credentials.
- App entitlement enforcement applies to cloud POS device enrollment, activation, sync ingestion and change-feed reads. It does not yet gate offline/local SQLite access before cloud identity integration.
