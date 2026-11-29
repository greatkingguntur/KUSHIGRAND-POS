# KUSHIGRAND POS

# KUSHIGRAND-POS
KUSHI GRAND SKML BRANCH

Offline-first restaurant point-of-sale application for Android phones and tablets.

## Technology
- Flutter and Dart
- SQLite for device-local persistence
- LAN synchronization planned for multi-device operation
- GitHub for source control

## Development setup
1. Install Flutter SDK and Android Studio with Android SDK.
2. Clone: `git clone https://github.com/greatkingguntur/KUSHIGRAND-POS.git`
3. Run `flutter pub get`.
4. Validate with `flutter doctor`.
5. Run with `flutter run` on an Android device or emulator.

## Build
`flutter build apk --release`

## Project principles
- Billing must work without internet access.
- Persist transactions locally before synchronization.
- Use stable IDs and idempotency keys to prevent duplicate orders/payments.
- Never silently discard queued transactions.
- Test calculations and persistence before production use.

The initial Flutter foundation is not yet a production billing system. Billing, database migrations, printer support, and LAN synchronization will be implemented and tested in subsequent milestones.
