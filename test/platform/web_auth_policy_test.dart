import 'package:flutter_test/flutter_test.dart';
import 'package:kushigrand_pos/platform/web_auth_policy.dart';

void main() {
  group('WebAuthPolicy', () {
    test('requires Google owner sign-in in the browser', () {
      expect(WebAuthPolicy.requiresGoogleOwnerSignIn(isWeb: true), isTrue);
    });

    test('keeps native staff authentication available', () {
      expect(WebAuthPolicy.requiresGoogleOwnerSignIn(isWeb: false), isFalse);
    });
  });
}
