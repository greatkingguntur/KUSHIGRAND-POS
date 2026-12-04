# Supabase development foundation

This folder contains PostgreSQL migrations for Funtastik's online-first cloud architecture.

## Current scope
- Tenant/restaurant records, owner memberships and POS device registry.
- Audit events, durable sync receipts and cloud change feed.
- RLS and server-side membership/role checks.
- Platform Super Admin allowlist, dashboard metrics, paginated restaurant directory, restaurant controls, subscription plan management, restaurant subscription overrides, trial bootstrap and platform audit ledger.\n- Super Admin approval gate for new restaurants before Master POS activation and companion-terminal enrollment.

## Super Admin security
- Platform administrators are explicit rows in `platform_admins`; restaurant-owner registration never grants platform access.
- Provision the first Super Admin out-of-band using a trusted operator/service-role process after the account exists in Supabase Auth. Never expose service-role credentials in Flutter or the browser.
- Platform tables have RLS enabled and no client policies. Browser clients must call authenticated Edge Functions; those functions verify the caller against `platform_admins` before using server-side access.
- The migration does not create a default Super Admin account or password.
- Trial bootstrap is service-role-only and idempotent. Payment collection and subscription enforcement are not enabled by this foundation.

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
- New restaurants are created in `pending` status. Only a platform administrator can approve them; approval is audited and unlocks the owner membership for Master POS onboarding.\n- Restaurant members access only their active tenant through guarded policies/RPCs.\n- Billing, Waiter and Kitchen terminals cannot be registered or activated until an active Master POS exists for that restaurant.
- Only owner/manager members can activate POS devices.
- Trusted Edge Functions validate user, restaurant and device before sync ingestion or change-feed reads.
- Cloud sync is not yet wired into Flutter; SQLite and LAN sync remain operational.
- Super Admin browser UI and owner onboarding remain subsequent implementation steps. The approval API is `manage-restaurant` with `action: "approve"`; `suspend` and `reactivate` remain supported. Management Edge Functions are available for dashboard, directory, plan and subscription operations; they must be deployed only after the hosted Supabase project and secure Super Admin identity are configured.
- Device credentials are server-issued and hashed at rest. Native sync clients are not yet integrated with these credentials.
- Subscription enforcement and payment collection remain disabled until end-to-end acceptance testing and explicit launch approval.
