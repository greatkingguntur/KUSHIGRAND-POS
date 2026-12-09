/// Platform startup decisions shared by Android and Web entry points.
abstract final class PlatformStartupPolicy {
  /// WorkManager is available on Android, not in browser runtimes.
  static bool shouldInitializeBackgroundSync({required bool isWeb}) => !isWeb;
}
