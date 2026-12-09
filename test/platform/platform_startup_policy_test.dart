import 'package:flutter_test/flutter_test.dart';
import 'package:kushigrand_pos/platform/platform_startup_policy.dart';

void main() {
  group('PlatformStartupPolicy', () {
    test('enables WorkManager on native platforms', () {
      expect(
        PlatformStartupPolicy.shouldInitializeBackgroundSync(isWeb: false),
        isTrue,
      );
    });

    test('does not initialize WorkManager in a browser', () {
      expect(
        PlatformStartupPolicy.shouldInitializeBackgroundSync(isWeb: true),
        isFalse,
      );
    });
  });
}
