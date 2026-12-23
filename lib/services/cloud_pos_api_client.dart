import 'dart:async';
import 'dart:convert';
import 'dart:io';

import '../data/sync_queue_repository.dart';

/// An HTTP response from the cloud POS API.
///
/// Authentication/authorization failures are permanent until terminal access
/// is restored; network and server failures remain retryable.
class CloudPosApiException implements Exception {
  const CloudPosApiException({
    required this.statusCode,
    required this.errorCode,
  });

  final int statusCode;
  final String errorCode;

  bool get isPermanentAccessFailure => statusCode == 401 || statusCode == 403;

  @override
  String toString() => 'Cloud POS request rejected (HTTP $statusCode): $errorCode';
}


/// Safely indexes per-event cloud acknowledgements. A repeated idempotency key
/// is ambiguous and must never be used to acknowledge an outbox event.
class CloudSyncResultIndex {
  CloudSyncResultIndex._(this.resultsByKey, this.ambiguousKeys);

  final Map<String, Map<String, dynamic>> resultsByKey;
  final Set<String> ambiguousKeys;

  factory CloudSyncResultIndex.fromRaw(Object? rawResults) {
    final resultsByKey = <String, Map<String, dynamic>>{};
    final ambiguousKeys = <String>{};
    if (rawResults is List) {
      for (final raw in rawResults) {
        if (raw is! Map<String, dynamic> ||
            raw['idempotency_key'] is! String) {
          continue;
        }
        final key = raw['idempotency_key'] as String;
        if (resultsByKey.containsKey(key)) {
          ambiguousKeys.add(key);
        } else {
          resultsByKey[key] = raw;
        }
      }
    }
    return CloudSyncResultIndex._(resultsByKey, ambiguousKeys);
  }
}

/// Minimal inbound feed contract so reconciliation can be integration-tested
/// independently from the authenticated HTTP transport.
abstract interface class CloudChangesClient {
  @override
  Future<Map<String, dynamic>> pullChanges({
    required int afterSequenceId,
    int limit = 100,
  });
}

/// Authenticated transport for the restaurant-scoped Supabase sync API.
///
/// The caller supplies the per-device secret from encrypted platform storage.
/// The Supabase publishable key identifies the project; the device credential
/// authenticates the terminal. Neither secret is logged or persisted here.
/// The durable SQLite outbox remains authoritative:
/// events are acknowledged only after the server confirms acceptance/duplicate.
class CloudPosApiClient implements CloudChangesClient {
  CloudPosApiClient({
    required Uri supabaseUrl,
    required String publishableKey,
    required String deviceToken,
    required String restaurantId,
    required String deviceId,
    HttpClient? httpClient,
  }) : _baseUri = _validateBaseUri(supabaseUrl),
       _publishableKey = _requiredSecret(publishableKey, 'publishableKey'),
       _deviceToken = _requiredSecret(deviceToken, 'deviceToken'),
       _restaurantId = _requiredId(restaurantId, 'restaurantId'),
       _deviceId = _requiredId(deviceId, 'deviceId'),
       _httpClient = httpClient ?? HttpClient() {
    if (_deviceToken.length < 32 || _deviceToken.length > 256) {
      throw ArgumentError.value(deviceToken, 'deviceToken',
          'Device credential must contain 32 to 256 characters.');
    }
  }

  final Uri _baseUri;
  final String _publishableKey;
  final String _deviceToken;
  final String _restaurantId;
  final String _deviceId;
  final HttpClient _httpClient;
  bool _closed = false;

  static Uri _validateBaseUri(Uri value) {
    if (value.scheme != 'https' ||
        !value.hasAuthority ||
        value.host.isEmpty ||
        value.userInfo.isNotEmpty ||
        value.hasQuery ||
        value.hasFragment ||
        (value.path.isNotEmpty && value.path != '/')) {
      throw ArgumentError.value(value, 'supabaseUrl',
          'A valid HTTPS Supabase project URL is required.');
    }
    return value.replace(path: '');
  }

  static String _requiredSecret(String value, String name) {
    final clean = value.trim();
    if (clean.isEmpty || clean.length > 4096) {
      throw ArgumentError.value(value, name, 'A valid credential is required.');
    }
    return clean;
  }

  static String _requiredId(String value, String name) {
    final clean = value.trim();
    if (!RegExp(r'^[0-9a-fA-F-]{16,64}$').hasMatch(clean)) {
      throw ArgumentError.value(value, name, 'A valid identifier is required.');
    }
    return clean;
  }

  Uri _functionUri(String functionName) =>
      _baseUri.replace(path: '/functions/v1/$functionName');

  Future<Map<String, dynamic>> _post(
    String functionName,
    Map<String, Object?> body,
  ) async {
    if (_closed) throw StateError('Cloud POS client is closed.');
    final request = await _httpClient
        .postUrl(_functionUri(functionName))
        .timeout(const Duration(seconds: 15));
    request.headers
      ..set(HttpHeaders.acceptHeader, 'application/json')
      ..set(HttpHeaders.contentTypeHeader, 'application/json')
      ..set(HttpHeaders.authorizationHeader, 'Bearer $_publishableKey')
      ..set('apikey', _publishableKey)
      ..set('x-pos-device-token', _deviceToken);
    request.write(jsonEncode(body));

    final response = await request.close().timeout(const Duration(seconds: 30));
    final responseText = await response
        .transform(utf8.decoder)
        .join()
        .timeout(const Duration(seconds: 15));
    Map<String, dynamic> decoded;
    try {
      final value = jsonDecode(responseText);
      if (value is! Map<String, dynamic>) {
        throw const FormatException('Expected a JSON object response.');
      }
      decoded = value;
    } on FormatException {
      throw HttpException(
        'Cloud sync returned an invalid response (HTTP ${response.statusCode}).',
        uri: _functionUri(functionName),
      );
    }
    if (response.statusCode < 200 || response.statusCode >= 300) {
      final code = decoded['error'];
      throw CloudPosApiException(
        statusCode: response.statusCode,
        errorCode: code is String && code.isNotEmpty
            ? code
            : 'http_${response.statusCode}',
      );
    }
    return decoded;
  }

  /// Sends one claimed outbox batch and advances only confirmed events.
  /// A missing/malformed per-event result is retried rather than discarded.
  Future<Map<String, int>> syncPending(
    SyncQueueRepository queue, {
    int limit = 50,
  }) async {
    if (limit < 1 || limit > 50) {
      throw ArgumentError.value(limit, 'limit', 'Must be between 1 and 50.');
    }
    final batch = await queue.claimBatch(limit: limit);
    if (batch.isEmpty) return {'accepted': 0, 'duplicates': 0, 'rejected': 0};

    final operations = batch.map((event) => <String, Object?>{
      'idempotency_key': event['idempotency_key'],
      'entity_type': event['entity_type'],
      'entity_id': event['entity_id'],
      'operation': event['operation'],
      'schema_version': 1,
      'payload': event['payload'],
    }).toList(growable: false);

    Map<String, dynamic> response;
    try {
      response = await _post('sync-batch', {
        'restaurant_id': _restaurantId,
        'device_id': _deviceId,
        'operations': operations,
      });
    } catch (error) {
      for (final event in batch) {
        await queue.recordFailure(
          event['idempotency_key'] as String,
          error: error.toString(),
        );
      }
      rethrow;
    }

    final rawResults = response['results'];
    if (rawResults is! List) {
      for (final event in batch) {
        await queue.recordFailure(
          event['idempotency_key'] as String,
          error: 'Cloud sync response did not contain per-event results.',
        );
      }
      throw const FormatException('Cloud sync response is missing results.');
    }

    final indexedResults = CloudSyncResultIndex.fromRaw(rawResults);
    final resultsByKey = indexedResults.resultsByKey;
    final ambiguousKeys = indexedResults.ambiguousKeys;

    var accepted = 0;
    var duplicates = 0;
    var rejected = 0;
    for (final event in batch) {
      final key = event['idempotency_key'] as String;
      final result = resultsByKey[key];
      final status = ambiguousKeys.contains(key) ? null : result?['status'];
      if (status == 'accepted' || status == 'duplicate') {
        final acknowledged = await queue.acknowledge(key);
        if (!acknowledged) {
          throw StateError('Could not acknowledge a confirmed cloud event.');
        }
        if (status == 'accepted') {
          accepted++;
        } else {
          duplicates++;
        }
      } else if (status == 'rejected') {
        await queue.reject(
          key,
          reason: result?['error'] is String
              ? result!['error'] as String
              : 'Cloud rejected this event.',
        );
        rejected++;
      } else {
        await queue.recordFailure(
          key,
          error: 'Cloud sync response omitted a valid result for this event.',
        );
      }
    }
    return {'accepted': accepted, 'duplicates': duplicates, 'rejected': rejected};
  }

  /// Reads the durable restaurant change feed. Applying changes is deliberately
  /// left to a domain-specific reconciler; callers must persist the returned
  /// cursor only after every change in the page has been applied successfully.
  Future<Map<String, dynamic>> pullChanges({
    required int afterSequenceId,
    int limit = 100,
  }) async {
    if (afterSequenceId < 0 || limit < 1 || limit > 200) {
      throw ArgumentError('Invalid cloud change-feed cursor or page size.');
    }
    return _post('sync-changes', {
      'restaurant_id': _restaurantId,
      'device_id': _deviceId,
      'after_sequence_id': afterSequenceId,
      'limit': limit,
    });
  }

  void close({bool force = false}) {
    if (_closed) return;
    _closed = true;
    _httpClient.close(force: force);
  }
}
