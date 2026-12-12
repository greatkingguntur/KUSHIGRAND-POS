# Funtastik POS™

Funtastik POS is a permanently free restaurant operations platform for Android and browser-based workspaces.

## Product access and payments

- All Funtastik POS features and all four workspaces (Master, Billing, Waiter and Kitchen) are free for every restaurant.
- There are no product plans, price tiers, trials, subscriptions, upgrades, or payments to Funtastik.
- The website and dashboard do not collect money.
- Billing POS records the tender selected by restaurant staff (for example cash, UPI QR paid directly to the restaurant, or a restaurant card terminal). Funtastik does not process or receive those customer payments.
- Restaurant roles, membership, and tenant isolation remain security controls; they are not paid feature gates.

## Technology

- Flutter and Dart for the Android application
- SQLite for device-local persistence
- HTTPS LAN synchronization with SHA-256 certificate fingerprint pinning
- Supabase Auth and database services for the browser POS
- GitHub for source control

## Development setup

1. Install Flutter SDK and Android Studio with Android SDK.
2. Clone: `git clone https://github.com/greatkingguntur/KUSHIGRAND-POS.git`
3. Run `flutter pub get`.
4. Validate with `flutter doctor`.
5. Run with `flutter run` on an Android device or emulator.

## Native Google sign-in return path

Master POS starts Google OAuth with the native callback URI `io.supabase.funtastik://login-callback/`. The generated Android runner registers that URI on the Flutter activity via `tool/ensure_android_platform.sh`, and `supabase/config.toml` includes it in Auth's additional redirect URL allowlist. After Google authentication, Supabase must redirect to this app URI so Android resumes Master POS; it must not use the website's `login.html` callback. The website callback remains separate for browser sign-in.

## Android platform setup

This repository currently keeps the Flutter application source without a committed Android runner. Generate the standard Android project with the Flutter SDK before opening the project in Android Studio or building locally:

`bash tool/ensure_android_platform.sh`

The script uses Flutter's official project generator and does not create signing keys or release credentials. CI runs this setup and builds a debug APK so Android Gradle/plugin compatibility is checked on every pull request.

## Build

`flutter build apk --release`

## Secure multi-terminal LAN sync

The dedicated master tablet starts an HTTPS listener on the restaurant LAN. Its self-signed certificate and private key are generated once and retained in encrypted platform storage. The private key is never committed to the repo. If the saved identity is incomplete, startup fails closed rather than silently creating a replacement that would invalidate terminal pins.

To pair a terminal:

1. Start Master LAN sync on the master tablet.
2. Copy the displayed `https://` address and SHA-256 certificate fingerprint.
3. Register the terminal and provide its device ID and one-time pairing token.
4. On the terminal, enter all four values and test pairing. The terminal stores the credentials and fingerprint in encrypted device storage.
5. All health, pairing and event requests use HTTPS. A terminal accepts the master certificate only when its SHA-256 DER fingerprint exactly matches the configured pin; HTTP downgrade is rejected.

The master listener also restricts peers to loopback or private LAN address ranges. This address policy is defense in depth, not a replacement for TLS. Keep the master tablet physically secure and on a trusted restaurant network. A changed certificate requires an intentional re-pair of every terminal.

Terminal delivery uses two paths on Android:
- Foreground delivery while the POS app is open (approximately every 30 seconds) and when the app resumes.
- Android WorkManager periodic delivery, scheduled only for paired terminals, with a 15-minute minimum interval and a connected-network constraint. The OS controls the actual run time; battery optimization, Doze and device policy can defer work, so this is not an exact 15-minute guarantee.

The background worker is for paired terminal devices; it queues an initial catch-up and a periodic task, reopens encrypted terminal credentials, validates the pinned HTTPS master and sends from the same durable SQLite outbox. The master tablet's HTTPS listener must remain started and its app process must remain alive; terminal background work does not host or restart the master. Existing leases, acknowledgements and idempotency keys protect against overlap and retries. Unpairing cancels the periodic task. Android force-stop prevents scheduled work until the user launches the app again. Orders, restaurant tender records and supported KOT/stock event types retain their documented event-specific limits.

## Database foundation

The first SQLite schema is in `lib/data/app_database.dart`. It creates restaurant, device, user, category, menu item and dining table records; orders and immutable order-item name/price snapshots; restaurant tender records; kitchen order tickets and ticket items; a durable sync queue with unique idempotency keys; audit logs and indexes for common POS queries.

Money is stored as integer paise to avoid floating-point rounding. Dates are stored as UTC epoch milliseconds. The database enables SQLite foreign-key enforcement and uses schema versioning. Unit tests use the FFI SQLite implementation so database behavior can be tested without an Android emulator.

## Project principles

- Billing must work without internet access.
- Persist transactions locally before synchronization.
- Use stable IDs and idempotency keys to prevent duplicate orders and tender records.
- Never silently discard queued transactions.
- Test calculations and persistence before production use.

The application includes offline billing and order workflows, secure LAN synchronization, verified local backups with retention and owner-managed restore, and receipt/KOT PDF generation. ESC/POS Bluetooth and LAN thermal printing is implemented, but real printer model compatibility, physical printer reliability testing and remaining production hardening still require device testing.


## Self-service kiosk (PR1 foundation)

The kiosk customer screen can run as a dedicated workspace so customers do not see
the Master POS navigation or staff pages. Build/run the Flutter web or Android
application with:

`--dart-define=POS_APP=kiosk`

Sign in with the restaurant owner account to initialize the assigned restaurant
workspace. The owner can enable or disable the kiosk and set its outlet display
label from Kiosk Settings. The kiosk reads the active menu and available
customizations from the same local POS catalogue. Food photo URLs are managed
from Menu > Edit item and must be publicly reachable over HTTPS.

Kiosk PR1 includes menu browsing, customization, cart review and dine-in /
takeaway selection. Order submission, token generation and Kitchen KOT handoff
are intentionally delivered in the following kiosk PRs.
