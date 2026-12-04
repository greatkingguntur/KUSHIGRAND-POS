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

## Trusted sync API (initial server-side slice)

The `sync-batch` Edge Function accepts authenticated batches of up to 50 operations.
It verifies the caller's active restaurant membership and the selected active POS
device, limits each JSON payload to 64 KiB, and sends each operation to the
transactional `ingest_sync_operation` RPC. The RPC writes the idempotency receipt
and durable change-feed event atomically. Replays with the same key and identical
operation return `duplicate`; reusing a key for different content is rejected.
Only the server-side service role can execute the ingestion RPC.

An owner/manager can activate a pending device using the guarded
`activate_pos_device` RPC. This is administrative activation, not yet a
cryptographic device identity or unattended device credential. Device-specific
credential issuance/rotation, change-feed download, Flutter integration and
business-domain event handlers remain later work. Do not treat this API as
production-ready until those pieces and tenant-isolation integration tests pass.

The APK workflow is manual-only (`workflow_dispatch`). It will not build or
upload APK artifacts on pushes or pull requests. Run it only after the owner
explicitly asks for APK publication.

## Next work

1. Add end-to-end integration tests for tenant isolation, device activation,
   idempotent replay and cursor replay across multiple pages.
2. Add cryptographic device identity/credential issuance and revocation.
3. Add cloud client adapters in Flutter while retaining SQLite and LAN fallback.
