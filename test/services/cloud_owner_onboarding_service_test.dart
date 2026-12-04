import 'package:flutter_test/flutter_test.dart';
import 'package:kushigrand_pos/services/cloud_owner_onboarding_service.dart';

void main() {
  CloudOwnerOnboardingService createService({
    Uri? url,
    String key = 'publishable-key',
  }) => CloudOwnerOnboardingService(
    supabaseUrl: url ?? Uri.parse('https://example.supabase.co'),
    publishableKey: key,
  );

  test('requires a trusted HTTPS Supabase project URL', () {
    expect(
      () => createService(url: Uri.parse('http://example.supabase.co')),
      throwsArgumentError,
    );
    expect(
      () => createService(url: Uri.parse('https://user:pass@example.supabase.co')),
      throwsArgumentError,
    );
    expect(
      () => createService(url: Uri.parse('https://example.supabase.co/path')),
      throwsArgumentError,
    );
  });

  test('requires a non-empty publishable key', () {
    expect(() => createService(key: '  '), throwsArgumentError);
  });

  test('validates restaurant records from the cloud', () {
    expect(
      () => CloudRestaurant.fromJson({'id': 'bad', 'name': 'Cafe'}),
      throwsFormatException,
    );
    final restaurant = CloudRestaurant.fromJson({
      'id': '01234567-89ab-cdef-0123-456789abcdef',
      'name': 'Kushi Grand',
      'status': 'pending',
    });
    expect(restaurant.name, 'Kushi Grand');
    expect(restaurant.status, 'pending');
  });

  test('session parsing requires both access and refresh credentials', () {
    expect(
      () => CloudOwnerSession.fromJson({
        'access_token': 'access',
        'user': {'id': 'user-id', 'email': 'owner@example.com'},
      }),
      throwsFormatException,
    );
  });

  test('close is idempotent and prevents subsequent requests', () async {
    final service = createService();
    service.close();
    expect(() => service.close(), returnsNormally);
    await expectLater(
      service.listRestaurants(const CloudOwnerSession(
        accessToken: 'access',
        refreshToken: 'refresh',
        userId: 'user',
        email: 'owner@example.com',
        expiresAt: null,
      )),
      throwsA(isA<StateError>()),
    );
  });
}
