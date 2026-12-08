# Shared Flutter application: Android and Web

## Product decision

Funtastik POS has one Flutter application and one set of POS workflows. Android
and Web are deployment targets of that application, not separate products with
independently implemented billing, waiter, kitchen, or master workspaces.

The existing `web/pos` JavaScript workspaces are a migration source/reference
only. New POS features must be implemented in Flutter and shared with Android.
Do not add new business rules or workflow implementations to the standalone
JavaScript POS.

## Target architecture

- **Presentation:** Flutter pages and shared widgets; responsive layout changes
  presentation only, never workflow semantics.
- **Domain and data:** Shared repositories, entities, calculations, validation,
  permissions, order lifecycle, and menu/customization rules.
- **Cloud:** Shared Supabase authentication, database, realtime, and server-side
  authorization. Web and Android use the same tenant boundaries and RPCs.
- **Local persistence:** Android retains its durable SQLite/offline-first
  capability. Web receives a browser-compatible persistence adapter with
  IndexedDB-backed storage and the same repository contract.
- **Platform integrations:** Native-only background workers, LAN sockets,
  Bluetooth printing, and device secure storage are isolated behind platform
  adapters. Browser code uses supported web alternatives or clearly disables
  only the unsupported peripheral integration.
- **Authentication:** A platform-specific entry/redirect flow is allowed.
  After authentication, both platforms enter the same POS shell and workflows.

## Required work batches / PR boundaries

1. **Platform foundation:** capability detection, web-safe startup, conditional
   imports, and a web build gate.
2. **Persistence and security:** browser database adapter, secure credential
   storage, schema/migration parity, and shared repository contract tests.
3. **Shared app shell and authentication:** same Flutter routes and workspaces;
   Google OAuth callback handling for Web; session restore and sign-out parity.
4. **Native integration boundaries:** isolate LAN sync, WorkManager, Bluetooth
   printing, and file/backup operations without changing Android behavior.
5. **Workspace parity:** Master, Billing, Waiter, and Kitchen pages use the same
   Flutter widgets and repositories on Android and Web; responsive layouts only.
6. **Verification and cutover:** browser integration tests, Android regression
   tests, Supabase/RLS checks, accessibility/viewport checks, and retire the
   standalone JavaScript POS after feature parity is proven.

## Acceptance criteria

- `flutter build web` succeeds in CI.
- The same Flutter route/page and repository implementation serves Android and
  Web for every POS workspace.
- Business calculations and order lifecycle tests run once against shared code.
- Browser storage survives reload and is isolated by authenticated user/tenant.
- Browser refresh/reconnect does not duplicate orders or payments.
- Web cannot access another restaurant by changing client-side identifiers.
- Android offline behavior, LAN pairing, background sync, and native printing
  continue to pass regression tests.
- A feature is not considered migrated merely because a similarly named
  JavaScript page exists.

## Important constraints

The current app startup and services assume native SQLite, WorkManager, LAN
HTTP sockets, and native printer plugins. A browser build is therefore not
just a responsive-layout change. These platform dependencies must be isolated
before enabling Web in production. Avoid replacing working Android behavior
with browser-specific branches inside business logic.
