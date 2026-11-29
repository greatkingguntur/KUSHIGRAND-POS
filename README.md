# KUSHIGRAND POS

# KUSHIGRAND-POS
KUSHI GRAND SKML BRANCH

Offline-first restaurant point-of-sale application for Android phones and tablets.

## Technology
- Flutter and Dart
- SQLite for device-local persistence
- HTTPS LAN synchronization with SHA-256 certificate fingerprint pinning
- GitHub for source control

## Development setup
1. Install Flutter SDK and Android Studio with Android SDK.
2. Clone: `git clone https://github.com/greatkingguntur/KUSHIGRAND-POS.git`
3. Run `flutter pub get`.
4. Validate with `flutter doctor`.
5. Run with `flutter run` on an Android device or emulator.

## Android platform setup

This repository currently keeps the Flutter application source without a committed Android runner. Generate the standard Android project with the Flutter SDK before opening the project in Android Studio or building locally:

`bash tool/ensure_android_platform.sh`

The script uses Flutter's official project generator and does not create signing keys or release credentials. CI runs this setup and builds a debug APK so Android Gradle/plugin compatibility is checked on every pull request.

## Build
`flutter build apk --release`

## Secure multi-terminal LAN sync

The dedicated master tablet starts an HTTPS listener on the restaurant LAN. Its
self-signed certificate and private key are generated once and retained in
encrypted platform storage. The private key is never committed to the repo.
If the saved identity is incomplete, startup fails closed rather than silently
creating a replacement that would invalidate terminal pins.

To pair a terminal:
1. Start Master LAN sync on the master tablet.
2. Copy the displayed `https://` address and SHA-256 certificate fingerprint.
3. Register the terminal and provide its device ID and one-time pairing token.
4. On the terminal, enter all four values and test pairing. The terminal stores
   the credentials and fingerprint in encrypted device storage.
5. All health, pairing and event requests use HTTPS. A terminal accepts the
   master certificate only when its SHA-256 DER fingerprint exactly matches
   the configured pin; HTTP downgrade is rejected.

The master listener also restricts peers to loopback or private LAN address
ranges. This address policy is defense in depth, not a replacement for TLS.
Keep the master tablet physically secure and on a trusted restaurant network.
A changed certificate requires an intentional re-pair of every terminal.

Terminal delivery currently runs while the terminal app is foregrounded and
on app resume; it is not a background service. Orders/payments and supported
KOT/stock event types have their documented event-specific support limits.

## Database foundation
The first SQLite schema is in `lib/data/app_database.dart`. It creates:
- Restaurant, device, user, category, menu item and dining table records
- Orders, immutable order-item name/price snapshots and payments
- Kitchen order tickets and ticket items
- A durable sync queue with unique idempotency keys
- Audit logs and indexes for common POS queries

Money is stored as integer paise to avoid floating-point rounding. Dates are stored as UTC epoch milliseconds. The database enables SQLite foreign-key enforcement and uses schema versioning. Unit tests use the FFI SQLite implementation so database behavior can be tested without an Android emulator.

## Project principles
- Billing must work without internet access.
- Persist transactions locally before synchronization.
- Use stable IDs and idempotency keys to prevent duplicate orders/payments.
- Never silently discard queued transactions.
- Test calculations and persistence before production use.

The initial database schema is a foundation, not a complete billing system. GST calculation rules, order workflows, LAN synchronization, printer support, backups and production hardening still need implementation and device testing.
