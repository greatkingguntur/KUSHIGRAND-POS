import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'cloud_owner_onboarding_service.dart';

class CloudPosDevice {
  const CloudPosDevice({
    required this.id,
    required this.displayName,
    required this.appRole,
    required this.platform,
    required this.status,
    this.lastSeenAt,
  });

  final String id;
  final String displayName;
  final String appRole;
  final String platform;
  final String status;
  final DateTime? lastSeenAt;

  factory CloudPosDevice.fromJson(Map<String, dynamic> json) {
    if (json['id'] is! String ||
        json['display_name'] is! String ||
        json['app_role'] is! String ||
        json['platform'] is! String ||
        json['status'] is! String) {
      throw const FormatException('Cloud POS device record is incomplete.');
    }
    return CloudPosDevice(
      id: json['id'] as String,
      displayName: json['display_name'] as String,
      appRole: json['app_role'] as String,
      platform: json['platform'] as String,
      status: json['status'] as String,
      lastSeenAt: json['last_seen_at'] is String
          ? DateTime.tryParse(json['last_seen_at'] as String)
          : null,
    );
  }
}

/// The raw device token is returned only at issuance/rotation time.
/// The caller must save it in platform secure storage and must not display or log it.
class IssuedPosDeviceCredential {
  const IssuedPosDeviceCredential({
    required this.deviceId,
    required this.token,
    required this.tokenVersion,
  });

  final String deviceId;
  final String token;
  final int tokenVersion;

  factory IssuedPosDeviceCredential.fromJson(Map<String, dynamic> json) {
    if (json['device_id'] is! String ||
        json['token'] is! String ||
        (json['token'] as String).length < 64 ||
        json['token_version'] is! num) {
      throw const FormatException('Device credential response is incomplete.');
    }
    return IssuedPosDeviceCredential(
      deviceId: json['device_id'] as String,
      token: json['token'] as String,
      tokenVersion: (json['token_version'] as num).toInt(),
    );
  }
}

/// Owner-controlled enrollment for Master, Billing, Waiter and Kitchen terminals.
/// Authorization and plan/app entitlement checks are enforced by Supabase RPCs.
class CloudPosDeviceEnrollmentService {
  CloudPosDeviceEnrollmentService({
    required Uri supabaseUrl,
    required String publishableKey,
    HttpClient? httpClient,
  }) : _baseUri = _validateUrl(supabaseUrl),
       _publishableKey = _required(publishableKey, 'publishableKey'),
       _httpClient = httpClient ?? HttpClient();

  final Uri _baseUri;
  final String _publishableKey;
  final HttpClient _httpClient;
  bool _closed = false;

  static const appRoles = {'master', 'billing', 'waiter', 'kitchen'};
  static final _uuid = RegExp(
    r'^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$',
  );

  static Uri _validateUrl(Uri value) {
    if (value.scheme != 'https' || !value.hasAuthority || value.host.isEmpty ||
        value.userInfo.isNotEmpty || value.hasQuery || value.hasFragment ||
        (value.path.isNotEmpty && value.path != '/')) {
      throw ArgumentError.value(value, 'supabaseUrl',
          'A valid HTTPS Supabase project URL is required.');
    }
    return value.replace(path: '');
  }

  static String _required(String value, String field) {
    final clean = value.trim();
    if (clean.isEmpty || clean.length > 4096) {
      throw ArgumentError.value(value, field, 'A valid value is required.');
    }
    return clean;
  }

  static String _uuidValue(String value, String field) {
    final clean = _required(value, field);
    if (!_uuid.hasMatch(clean)) {
      throw ArgumentError.value(value, field, 'A valid UUID is required.');
    }
    return clean;
  }

  Uri _uri(String path, [String? query]) =>
      _baseUri.replace(path: path, query: query);

  Future<dynamic> _request(
    String method,
    Uri uri, {
    required String accessToken,
    Map<String, Object?>? body,
  }) async {
    if (_closed) throw StateError('Device enrollment client is closed.');
    final token = _required(accessToken, 'accessToken');
    final request = await _httpClient.openUrl(method, uri)
        .timeout(const Duration(seconds: 15));
    request.headers
      ..set(HttpHeaders.acceptHeader, 'application/json')
      ..set('apikey', _publishableKey)
      ..set(HttpHeaders.authorizationHeader, 'Bearer $token');
    if (body != null) {
      request.headers.set(HttpHeaders.contentTypeHeader, 'application/json');
      request.write(jsonEncode(body));
    }
    final response = await request.close().timeout(const Duration(seconds: 30));
    final text = await response.transform(utf8.decoder).join()
        .timeout(const Duration(seconds: 15));
    dynamic decoded;
    if (text.isNotEmpty) {
      try {
        decoded = jsonDecode(text);
      } on FormatException {
        throw HttpException(
          'Cloud service returned an invalid response (HTTP ${response.statusCode}).',
          uri: uri,
        );
      }
    }
    if (response.statusCode < 200 || response.statusCode >= 300) {
      final map = decoded is Map<String, dynamic>
          ? decoded
          : const <String, dynamic>{};
      final code = map['message'] ?? map['error'] ?? map['details'];
      throw HttpException(
        code is String && code.isNotEmpty
            ? 'Device operation failed: ${code.substring(0, code.length > 180 ? 180 : code.length)}'
            : 'Device operation failed (HTTP ${response.statusCode}).',
        uri: uri,
      );
    }
    return decoded;
  }

  Future<List<CloudPosDevice>> listDevices({
    required CloudOwnerSession session,
    required String restaurantId,
  }) async {
    final restaurant = _uuidValue(restaurantId, 'restaurantId');
    final result = await _request(
      'GET',
      _uri('/rest/v1/pos_devices',
          'select=id,display_name,app_role,platform,status,last_seen_at'
          '&restaurant_id=eq.$restaurant'
          '&order=created_at.asc'),
      accessToken: session.accessToken,
    );
    if (result is! List) {
      throw const FormatException('Cloud POS device list is invalid.');
    }
    return result.map((item) {
      if (item is! Map<String, dynamic>) {
        throw const FormatException('Cloud POS device record is invalid.');
      }
      return CloudPosDevice.fromJson(item);
    }).toList(growable: false);
  }

  Future<String> registerDevice({
    required CloudOwnerSession session,
    required String restaurantId,
    required String displayName,
    required String appRole,
    String platform = 'android',
    String? appVersion,
  }) async {
    final restaurant = _uuidValue(restaurantId, 'restaurantId');
    final name = _required(displayName, 'displayName');
    final role = appRole.trim().toLowerCase();
    final os = platform.trim().toLowerCase();
    if (name.length > 80 || !appRoles.contains(role) ||
        !{'android', 'ios', 'web', 'other'}.contains(os) ||
        (appVersion != null && appVersion.length > 40)) {
      throw ArgumentError('Invalid device name, app role, platform or app version.');
    }
    final result = await _request(
      'POST',
      _uri('/rest/v1/rpc/register_pos_device'),
      accessToken: session.accessToken,
      body: {
        'p_restaurant_id': restaurant,
        'p_display_name': name,
        'p_app_role': role,
        'p_platform': os,
        'p_app_version': appVersion,
      },
    );
    if (result is! String || !_uuid.hasMatch(result)) {
      throw const FormatException('Device registration did not return a valid ID.');
    }
    return result;
  }

  Future<bool> activateDevice({
    required CloudOwnerSession session,
    required String restaurantId,
    required String deviceId,
  }) async {
    final result = await _request(
      'POST',
      _uri('/rest/v1/rpc/activate_pos_device'),
      accessToken: session.accessToken,
      body: {
        'p_restaurant_id': _uuidValue(restaurantId, 'restaurantId'),
        'p_device_id': _uuidValue(deviceId, 'deviceId'),
      },
    );
    if (result is! bool) {
      throw const FormatException('Device activation response is invalid.');
    }
    return result;
  }

  Future<IssuedPosDeviceCredential> issueCredential({
    required CloudOwnerSession session,
    required String restaurantId,
    required String deviceId,
  }) async {
    final result = await _credentialAction(
      session: session,
      restaurantId: restaurantId,
      deviceId: deviceId,
      action: 'issue',
    );
    if (result is! Map<String, dynamic>) {
      throw const FormatException('Device credential response is invalid.');
    }
    return IssuedPosDeviceCredential.fromJson(result);
  }

  Future<IssuedPosDeviceCredential> rotateCredential({
    required CloudOwnerSession session,
    required String restaurantId,
    required String deviceId,
  }) async {
    final result = await _credentialAction(
      session: session,
      restaurantId: restaurantId,
      deviceId: deviceId,
      action: 'rotate',
    );
    if (result is! Map<String, dynamic>) {
      throw const FormatException('Device credential response is invalid.');
    }
    return IssuedPosDeviceCredential.fromJson(result);
  }

  Future<bool> revokeCredential({
    required CloudOwnerSession session,
    required String restaurantId,
    required String deviceId,
  }) async {
    final result = await _credentialAction(
      session: session,
      restaurantId: restaurantId,
      deviceId: deviceId,
      action: 'revoke',
    );
    if (result is! Map<String, dynamic> || result['revoked'] is! bool) {
      throw const FormatException('Credential revoke response is invalid.');
    }
    return result['revoked'] as bool;
  }

  Future<dynamic> _credentialAction({
    required CloudOwnerSession session,
    required String restaurantId,
    required String deviceId,
    required String action,
  }) => _request(
    'POST',
    _uri('/functions/v1/manage-device-credential'),
    accessToken: session.accessToken,
    body: {
      'restaurant_id': _uuidValue(restaurantId, 'restaurantId'),
      'device_id': _uuidValue(deviceId, 'deviceId'),
      'action': action,
    },
  );

  void close() {
    if (_closed) return;
    _closed = true;
    _httpClient.close(force: true);
  }
}
