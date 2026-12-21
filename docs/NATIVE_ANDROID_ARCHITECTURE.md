# Native Android architecture contract

## Non-negotiable platform boundary

The Funtastik Android application is a native Flutter application. Android screens and navigation must be implemented with Flutter widgets and native platform integrations. The Android app must never render the website or Web POS inside a WebView, iframe, embedded browser, hosted HTML screen, or website-based fallback.

The Web POS remains a separately deployed web application. Android and Web POS may share Supabase, database contracts, business rules, and synchronization protocols, but they must not share a browser-rendered screen layer.

## Required implementation rules

- Build every Android module as native Flutter screens: Master, Billing, Waiter, Kitchen, Hotel, Room Management, Reservations, Guest Management, Housekeeping, Maintenance, Laundry, Inventory, Recipes, Purchasing, Reports, Analytics, Settings, and Administration.
- Use Flutter navigation, application state, local SQLite persistence, and the existing sync runtimes.
- Preserve offline operation and queue durable mutations for cloud/LAN synchronization.
- Do not add `webview_flutter`, `flutter_inappwebview`, or another embedded-browser package to the Flutter application.
- Do not add a WebView fallback when a native module is unfinished. Implement the native workflow or clearly present an unavailable native workflow state.
- Keep website-only assets and browser code in the web application; do not use them to render Android screens.

## Verification gate

`test/platform/native_android_architecture_test.dart` enforces the dependency and Dart-source WebView prohibition. The Flutter CI must run this test on every push.

This static guard is necessary but not sufficient for release certification. Before release, inspect the Android build configuration and every navigation route, install the APK on a real Android device, and verify the complete module flows and offline/sync behavior. A passing static test does not establish full Hotel feature parity or runtime correctness.
