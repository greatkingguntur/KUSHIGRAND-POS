# Flutter Web persistence

The shared Flutter app keeps the existing `sqflite` API and repository layer.
On Android/iOS the native sqflite plugin remains responsible for SQLite. On
Web, `sqflite_common_ffi_web` supplies SQLite compiled to WebAssembly and
persists database pages in IndexedDB.

## Startup

`initializePlatformDatabaseFactory()` must run after Flutter binding
initialization and before `AppDatabase.instance.database` is first accessed.
A conditional import ensures native builds do not import the browser-only
implementation.

## Build asset setup

Before building/deploying Flutter Web, run:

```sh
dart run sqflite_common_ffi_web:setup
flutter build web
```

The setup command generates `web/sqlite3.wasm` and `web/sqflite_sw.js`.
Both must be served from the same origin as the Flutter app. The build pipeline
must run setup after dependency resolution so generated files match the locked
package version.

## Data and security notes

- IndexedDB is origin-scoped; use a stable production HTTPS origin.
- Browser storage is not a substitute for server-side tenant authorization.
- Keep user/restaurant scoping in repositories and Supabase RLS/RPCs.
- Web SQLite support is experimental upstream. Validate persistence, concurrent
  tabs, reload/recovery, browser storage quota, and migrations before rollout.
- Do not use the browser adapter as a reason to remove Android's offline DB.
