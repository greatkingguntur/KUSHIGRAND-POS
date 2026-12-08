import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kushigrand_pos/platform/pos_platform.dart';

void main() {
  group('PosPlatform', () {
    test('reports the runtime platform consistently', () {
      expect(PosPlatform.isWeb, kIsWeb);
      if (kIsWeb) {
        expect(PosPlatform.isAndroid, isFalse);
        expect(PosPlatform.isIOS, isFalse);
        expect(PosPlatform.isDesktop, isFalse);
      }
    });

    test('does not expose native-only integrations in a browser', () {
      if (kIsWeb) {
        expect(PosPlatform.supportsBackgroundWorkers, isFalse);
        expect(PosPlatform.supportsBluetoothPrinting, isFalse);
        expect(PosPlatform.supportsLanSync, isFalse);
      }
    });

    test('native capability flags are mutually consistent', () {
      if (!kIsWeb) {
        expect(
          PosPlatform.supportsBackgroundWorkers,
          isNot(PosPlatform.isDesktop),
        );
        expect(
          PosPlatform.supportsBluetoothPrinting,
          isNot(PosPlatform.isDesktop),
        );
        expect(PosPlatform.supportsLanSync, isNot(PosPlatform.isDesktop));
      }
    });
  });
}
