import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:kushigrand_pos/services/cloud_pos_api_client.dart';

void main() {
  const validId = '0123456789abcdef0123456789abcdef';

  CloudPosApiClient createClient({
    Uri? url,
    String? deviceToken,
    HttpClient? httpClient,
  }) => CloudPosApiClient(
    supabaseUrl: url ?? Uri.parse('https://example.supabase.co'),
    publishableKey: 'publishable-key',
    deviceToken: deviceToken ?? List.filled(64, 'd').join(),
    restaurantId: '01234567-89ab-cdef-0123-456789abcdef',
    deviceId: validId,
    httpClient: httpClient,
  );

  test('classifies unauthorized and forbidden responses as permanent access failures', () {
    expect(
      const CloudPosApiException(statusCode: 401, errorCode: 'invalid_device_credential')
          .isPermanentAccessFailure,
      isTrue,
    );
    expect(
      const CloudPosApiException(statusCode: 403, errorCode: 'active_device_required')
          .isPermanentAccessFailure,
      isTrue,
    );
    expect(
      const CloudPosApiException(statusCode: 503, errorCode: 'service_unavailable')
          .isPermanentAccessFailure,
      isFalse,
    );
  });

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
    expect(() => createClient(deviceToken: 'short'), throwsArgumentError);
    expect(
      () => CloudPosApiClient(
        supabaseUrl: Uri.parse('https://example.supabase.co'),
        publishableKey: 'publishable-key',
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
  test('marks duplicate idempotency keys ambiguous regardless of response order', () {
    final index = CloudSyncResultIndex.fromRaw([
      {'idempotency_key': 'event-a', 'status': 'rejected'},
      {'idempotency_key': 'event-b', 'status': 'accepted'},
      {'idempotency_key': 'event-a', 'status': 'accepted'},
    ]);

    expect(index.ambiguousKeys, contains('event-a'));
    expect(index.resultsByKey['event-a']?['status'], 'rejected');
    expect(index.resultsByKey['event-b']?['status'], 'accepted');
  });

  test('ignores malformed result entries and keeps unique acknowledgements', () {
    final index = CloudSyncResultIndex.fromRaw([
      null,
      'not-an-object',
      {'status': 'accepted'},
      {'idempotency_key': 'event-a', 'status': 'accepted'},
    ]);

    expect(index.ambiguousKeys, isEmpty);
    expect(index.resultsByKey.keys, ['event-a']);
  });

  test('marks repeated keys ambiguous even when statuses are identical', () {
    final index = CloudSyncResultIndex.fromRaw([
      {'idempotency_key': 'event-a', 'status': 'accepted'},
      {'idempotency_key': 'event-a', 'status': 'accepted'},
    ]);

    expect(index.ambiguousKeys, {'event-a'});
  });

}
