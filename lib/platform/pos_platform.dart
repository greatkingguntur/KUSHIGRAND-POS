import 'package:flutter/foundation.dart';

/// Central platform capability checks for the shared Android and Web app.
///
/// Keep business logic and POS screens platform-neutral. Gate only the
/// integrations that genuinely require a native runtime (background workers,
/// LAN sockets, Bluetooth printing, and native secure-storage configuration).
abstract final class PosPlatform {
  static bool get isWeb => kIsWeb;

  static bool get isAndroid =>
      !kIsWeb && defaultTargetPlatform == TargetPlatform.android;

  static bool get isIOS =>
      !kIsWeb && defaultTargetPlatform == TargetPlatform.iOS;

  static bool get isDesktop =>
      !kIsWeb &&
      (defaultTargetPlatform == TargetPlatform.windows ||
          defaultTargetPlatform == TargetPlatform.macOS ||
          defaultTargetPlatform == TargetPlatform.linux);

  /// WorkManager is a native Android/iOS facility, not a browser capability.
  static bool get supportsBackgroundWorkers => !kIsWeb && !isDesktop;

  /// The current ESC/POS Bluetooth plugin is a native-device integration.
  static bool get supportsBluetoothPrinting => !kIsWeb && !isDesktop;

  /// Raw TCP sockets and the certificate-pinned local Master server are not
  /// available to a browser. Web terminals must use the shared cloud API.
  static bool get supportsLanSync => !kIsWeb && !isDesktop;
}
