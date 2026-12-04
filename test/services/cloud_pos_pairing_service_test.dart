import 'package:flutter_test/flutter_test.dart';
import 'package:kushigrand_pos/services/cloud_pos_pairing_service.dart';

void main() {
  test('requires a trusted HTTPS Supabase URL and publishable key', () {
    expect(() => CloudPosPairingService(
      supabaseUrl: Uri.parse('http://example.supabase.co'), publishableKey: 'key'), throwsArgumentError);
    expect(() => CloudPosPairingService(
      supabaseUrl: Uri.parse('https://example.supabase.co/path'), publishableKey: 'key'), throwsArgumentError);
    expect(() => CloudPosPairingService(
      supabaseUrl: Uri.parse('https://example.supabase.co'), publishableKey: ' '), throwsArgumentError);
  });

  test('parses a valid short-lived pairing code', () {
    final pairing = CloudPosPairingCode.fromJson({
      'pairing_id': '01234567-89ab-cdef-0123-456789abcdef',
      'code': '23456789AB',
      'app_role': 'billing',
      'display_name': 'Billing Counter',
      'expires_at': DateTime.now().add(const Duration(minutes: 4)).toIso8601String(),
    });
    expect(pairing.appRole, 'billing');
    expect(pairing.code, '23456789AB');
    expect(() => CloudPosPairingCode.fromJson({
      'pairing_id': 'id', 'code': '123', 'app_role': 'billing',
      'display_name': 'Billing', 'expires_at': DateTime.now().toIso8601String(),
    }), throwsFormatException);
  });

  test('paired terminal response requires complete credential data', () {
    final device = ClaimedCloudPosDevice.fromJson({
      'restaurant_id': '01234567-89ab-cdef-0123-456789abcdef',
      'device_id': '11234567-89ab-cdef-0123-456789abcdef',
      'token': List.filled(64, 'a').join(),
      'token_version': 1,
      'app_role': 'waiter',
    });
    expect(device.appRole, 'waiter');
    expect(device.tokenVersion, 1);
    expect(() => ClaimedCloudPosDevice.fromJson({'device_id': 'bad'}), throwsFormatException);
  });

  test('validates claimed credential cleanup proof locally', () async {
    final service = CloudPosPairingService(
      supabaseUrl: Uri.parse('https://example.supabase.co'),
      publishableKey: 'publishable-key',
    );
    await expectLater(
      service.abandonClaimedDevice(
        deviceId: 'not-a-uuid',
        token: List.filled(64, 'a').join(),
      ),
      throwsArgumentError,
    );
    await expectLater(
      service.abandonClaimedDevice(
        deviceId: '01234567-89ab-cdef-0123-456789abcdef',
        token: 'short',
      ),
      throwsArgumentError,
    );
    service.close();
  });

  test('validates pairing code locally before network use', () async {
    final service = CloudPosPairingService(
      supabaseUrl: Uri.parse('https://example.supabase.co'), publishableKey: 'publishable-key');
    await expectLater(service.claimPairingCode('not-valid', expectedAppRole: 'billing'), throwsArgumentError);
    service.close();
    service.close();
    await expectLater(service.claimPairingCode('23456789AB', expectedAppRole: 'billing'), throwsA(isA<StateError>()));
  });
}
