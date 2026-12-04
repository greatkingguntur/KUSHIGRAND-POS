# Supabase development foundation

This folder contains the first PostgreSQL migration for Funtastik's online-first cloud architecture.

## Current scope

- Tenant/restaurant records and owner membership bootstrap.
- Restaurant membership roles: owner, manager, cashier, server and kitchen.
- POS device registry for Master, Billing, Waiter and Kitchen apps.
- Audit event foundation.
- Durable sync operation receipts and cloud change feed.
- Row Level Security (RLS) and server-side membership/role checks.

This is a schema foundation only. It does **not** yet connect the Flutter apps, migrate SQLite data, create a production Supabase project, implement the sync API, or enforce subscriptions. Existing LAN sync remains unchanged.

## Free local development

Install the Supabase CLI and Docker Desktop, then run:

```bash
supabase start
supabase db reset
```

Local Supabase and Docker run on the developer machine. They do not require a hosted Supabase project or paid plan. Docker Desktop licensing may have separate terms depending on how it is used; an alternative Docker Engine environment can be used where appropriate.

To inspect the local database:

```bash
supabase status
```

Do not commit `.env`, access tokens, database passwords, service-role keys or payment secrets. Flutter applications must never contain a Supabase service-role key.

## Security model

- Authenticated users can only read rows belonging to an active restaurant membership.
- Restaurant creation atomically creates the caller as its initial owner.
- Only owner/manager members can register a POS device.
- Newly registered devices remain `pending`; activation and device credential issuance are deliberately reserved for the trusted device-enrollment API.
- Sync receipt and cloud change-feed writes are not granted to Flutter clients. A future trusted backend endpoint must validate actor, device, tenant, event schema, business permissions and idempotency before writing.
- No client-provided restaurant ID is trusted without checking the authenticated membership.

## Next work

1. Add automated database tests for tenant isolation, bootstrap and device registration.
2. Implement trusted device enrollment and authenticated sync endpoints.
3. Add cloud client adapters in Flutter while retaining SQLite and LAN fallback.
