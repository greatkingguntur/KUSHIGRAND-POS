import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:kushigrand_pos/services/cloud_pos_api_client.dart';

void main() {
  const validId = '0123456789abcdef0123456789abcdef';

  CloudPosApiClient createClient({
    Uri? url,
    String accessToken = 'user-access-token',
    String? deviceToken,
    HttpClient? httpClient,
  }) => CloudPosApiClient(
    supabaseUrl: url ?? Uri.parse('https://example.supabase.co'),
    publishableKey: 'publishable-key',
    accessToken: accessToken,
    deviceToken: deviceToken ?? List.filled(64, 'd').join(),
    restaurantId: '01234567-89ab-cdef-0123-456789abcdef',
    deviceId: validId,
    httpClient: httpClient,
  );

  test('requires an HTTPS Supabase endpoint', () {
    expect(
      () => createClient(url: Uri.parse('http://example.supabase.co')),
      throwsArgumentError,
    );
    expect(
      () => createClient(url: Uri.parse('https://user:pass@example.supabase.co')),
      throwsArgumentError,
    );
  });

  test('requires non-empty credentials and valid device identity', () {
    expect(() => createClient(accessToken: ' '), throwsArgumentError);
    expect(() => createClient(deviceToken: 'short'), throwsArgumentError);
    expect(
      () => CloudPosApiClient(
        supabaseUrl: Uri.parse('https://example.supabase.co'),
        publishableKey: 'publishable-key',
        accessToken: 'user-access-token',
        deviceToken: List.filled(64, 'd').join(),
        restaurantId: 'not-a-restaurant-id',
        deviceId: validId,
      ),
      throwsArgumentError,
    );
  });

  test('close is safe to call more than once', () {
    final client = createClient();
    client.close();
    expect(() => client.close(), returnsNormally);
  });

  test('client rejects requests after close', () async {
    final client = createClient(httpClient: HttpClient());
    client.close();
    await expectLater(
      client.pullChanges(afterSequenceId: 0),
      throwsA(isA<StateError>()),
    );
  });
}
