# PR15 — Final Production Certification and Android Hotel POS Release

## Scope

PR15 is the final certification gate for the native Flutter Android Hotel POS and shared restaurant/hotel platform. Automated tests and real-device certification are reported separately.

## Automated gates

- [ ] Repository-wide `flutter analyze` passes.
- [ ] Hotel domain unit tests pass.
- [ ] Hotel repository and SQLite migration tests pass.
- [ ] Flutter widget tests pass.
- [ ] Android integration tests run on an Android emulator.
- [ ] Reservation, room editing and cancellation-dismissal behavior is covered.
- [ ] Offline outbox, LAN transport, cloud inbox and replay tests pass.
- [ ] Supabase migration, RLS and tenant-isolation SQL tests pass.
- [ ] Payment/refund idempotency and room-allocation conflict tests pass.
- [ ] Web-to-Android and Android-to-Web sync regression tests pass.
- [ ] Existing restaurant POS tests pass.
- [ ] All five required GitHub checks pass on the final PR head.

## Android release gates

- [ ] Android platform runner is generated and the merged manifest is inspected.
- [ ] App permissions, deep links, navigation, background lifecycle and resume behavior are checked.
- [ ] All five POS APK build outputs are generated and their checksums recorded.
- [ ] Hotel APK is installed on a physical Android phone.
- [ ] Hotel Dashboard loads for an authorized hotel owner/manager.
- [ ] Every room tile opens its native Flutter workspace and the room actions work.
- [ ] Reservation create/edit/cancel, check-in, checkout, and error recovery are exercised.
- [ ] Offline use, process restart, LAN sync and cloud recovery are exercised on-device.
- [ ] Screenshots, device/OS details, test date, APK SHA-256 and test outcomes are attached to the release evidence.

## Release policy

An emulator integration test is not a physical-device test. A passing CI build is not proof of production installation. Do not mark physical Android acceptance complete until the real device run is recorded.

The current APK workflow publishes debug APKs for installation and validation. A production-signed release APK additionally requires the repository's Android signing configuration and credentials. Do not label a debug-key or unsigned APK as a production-signed release.

## 16-point synchronization acceptance

The release evidence must verify hotel and restaurant event publishing, shared cloud feed, Android inbox, entity versions, stale-event rejection, SQLite upgrades, durable outbox, Web reconciliation, shared event identity, idempotent processing, duplicate prevention, financial conflict protection, room-allocation conflict protection, offline retry/recovery, sync operator controls, and Android ↔ LAN ↔ Cloud ↔ Web end-to-end behavior.

No acceptance point is complete solely because a source file or test exists; the final CI and physical evidence must pass.
