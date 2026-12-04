import 'package:flutter_test/flutter_test.dart';
import 'package:kushigrand_pos/services/cloud_owner_onboarding_service.dart';
import 'package:kushigrand_pos/services/cloud_pos_device_enrollment_service.dart';
void main() {
  CloudPosDeviceEnrollmentService createService({
    Uri? url,
    String key = 'publishable-key',
  }) => CloudPosDeviceEnrollmentService(
    supabaseUrl: url ?? Uri.parse('https://example.supabase.co'),
    publishableKey: key,
  );

  test('requires a trusted HTTPS Supabase URL and publishable key', () {
    expect(
      () => createService(url: Uri.parse('http://example.supabase.co')),
      throwsArgumentError,
    );
    expect(
      () => createService(url: Uri.parse('https://example.supabase.co/path')),
      throwsArgumentError,
    );
    expect(() => createService(key: ' '), throwsArgumentError);
  });

  test('accepts complete device records and parses last seen timestamp', () {
    final device = CloudPosDevice.fromJson({
      'id': '01234567-89ab-cdef-0123-456789abcdef',
      'display_name': 'Billing Counter 1',
      'app_role': 'billing',
      'platform': 'android',
      'status': 'active',
      'last_seen_at': '2026-12-04T10:00:00Z',
    });
    expect(device.appRole, 'billing');
    expect(device.status, 'active');
    expect(device.lastSeenAt, isNotNull);
    expect(
      () => CloudPosDevice.fromJson({'id': 'bad'}),
      throwsFormatException,
    );
  });

  test('device credentials require a one-time secret and version', () {
    expect(
      () => IssuedPosDeviceCredential.fromJson({
        'device_id': '01234567-89ab-cdef-0123-456789abcdef',
        'token': 'short',
        'token_version': 1,
      }),
      throwsFormatException,
    );
    final credential = IssuedPosDeviceCredential.fromJson({
      'device_id': '01234567-89ab-cdef-0123-456789abcdef',
      'token': List.filled(64, 'a').join(),
      'token_version': 2,
    });
    expect(credential.tokenVersion, 2);
    expect(credential.token.length, 64);
  });

  test('closed enrollment client rejects future operations', () async {
    final service = createService();
    service.close();
    service.close();
    await expectLater(
      service.listDevices(
        session: const CloudOwnerSession(
          accessToken: 'access',
          refreshToken: 'refresh',
          userId: 'owner',
          email: 'owner@example.com',
          expiresAt: null,
        ),
        restaurantId: '01234567-89ab-cdef-0123-456789abcdef',
      ),
      throwsA(isA<StateError>()),
    );
  });
}
