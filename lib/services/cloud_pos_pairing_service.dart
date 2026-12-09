import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'cloud_owner_onboarding_service.dart';

class CloudPosPairingCode {
  const CloudPosPairingCode({required this.code, required this.pairingId, required this.appRole, required this.displayName, required this.expiresAt});
  final String code;
  final String pairingId;
  final String appRole;
  final String displayName;
  final DateTime expiresAt;

  factory CloudPosPairingCode.fromJson(Map<String, dynamic> json) {
    if (json['code'] is! String ||
        !RegExp(r'^[23456789ABCDEFGHJKLMNPQRSTUVWXYZ]{10}$').hasMatch(json['code'] as String) ||
        json['pairing_id'] is! String || json['app_role'] is! String ||
        json['display_name'] is! String || json['expires_at'] is! String) {
      throw const FormatException('Pairing code response is incomplete.');
    }
    final expiry = DateTime.tryParse(json['expires_at'] as String);
    if (expiry == null || !expiry.isAfter(DateTime.now())) {
      throw const FormatException('Pairing code is already expired.');
    }
    return CloudPosPairingCode(
      code: json['code'] as String,
      pairingId: json['pairing_id'] as String,
      appRole: json['app_role'] as String,
      displayName: json['display_name'] as String,
      expiresAt: expiry,
    );
  }
}

class ClaimedCloudPosDevice {
  const ClaimedCloudPosDevice({required this.restaurantId, required this.deviceId, required this.token, required this.tokenVersion, required this.appRole});
  final String restaurantId;
  final String deviceId;
  final String token;
  final int tokenVersion;
  final String appRole;

  factory ClaimedCloudPosDevice.fromJson(Map<String, dynamic> json) {
    if (json['restaurant_id'] is! String || json['device_id'] is! String ||
        json['token'] is! String || (json['token'] as String).length < 64 ||
        json['token_version'] is! num || json['app_role'] is! String) {
      throw const FormatException('Paired device response is incomplete.');
    }
    return ClaimedCloudPosDevice(
      restaurantId: json['restaurant_id'] as String,
      deviceId: json['device_id'] as String,
      token: json['token'] as String,
      tokenVersion: (json['token_version'] as num).toInt(),
      appRole: json['app_role'] as String,
    );
  }
}

/// One-time pairing between an enrolled Master POS and a companion terminal.
class CloudPosPairingService {
  CloudPosPairingService({required Uri supabaseUrl, required String publishableKey, HttpClient? httpClient})
      : _baseUri = _validateUrl(supabaseUrl),
        _publishableKey = _required(publishableKey, 'publishableKey'),
        _httpClient = httpClient ?? HttpClient();

  final Uri _baseUri;
  final String _publishableKey;
  final HttpClient _httpClient;
  bool _closed = false;
  static final _uuid = RegExp(r'^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$');

  static Uri _validateUrl(Uri value) {
    if (value.scheme != 'https' || !value.hasAuthority || value.host.isEmpty ||
        value.userInfo.isNotEmpty || value.hasQuery || value.hasFragment ||
        (value.path.isNotEmpty && value.path != '/')) {
      throw ArgumentError.value(value, 'supabaseUrl', 'A valid HTTPS Supabase URL is required.');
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

  Future<dynamic> _request(Map<String, Object?> body, {String? accessToken}) async {
    if (_closed) throw StateError('Pairing client is closed.');
    final uri = _baseUri.replace(path: '/functions/v1/pair-pos-device');
    final request = await _httpClient.postUrl(uri).timeout(const Duration(seconds: 15));
    request.headers
      ..set(HttpHeaders.acceptHeader, 'application/json')
      ..set(HttpHeaders.contentTypeHeader, 'application/json')
      ..set('apikey', _publishableKey);
    request.headers.set(
      HttpHeaders.authorizationHeader,
      accessToken == null ? 'Bearer $_publishableKey' : 'Bearer ${_required(accessToken, 'accessToken')}',
    );
    request.write(jsonEncode(body));
    final response = await request.close().timeout(const Duration(seconds: 30));
    final raw = await response.transform(utf8.decoder).join().timeout(const Duration(seconds: 15));
    dynamic decoded;
    if (raw.isNotEmpty) {
      try {
        decoded = jsonDecode(raw);
      } on FormatException {
        throw HttpException('Pairing service returned an invalid response.', uri: uri);
      }
    }
    if (response.statusCode < 200 || response.statusCode >= 300) {
      final map = decoded is Map<String, dynamic> ? decoded : const <String, dynamic>{};
      final message = map['message'] ?? map['error'];
      final safeMessage = message is String && message.isNotEmpty
          ? message.substring(0, message.length > 180 ? 180 : message.length)
          : 'HTTP ${response.statusCode}';
      throw HttpException('Pairing failed: $safeMessage', uri: uri);
    }
    return decoded;
  }

  Future<CloudPosPairingCode> createPairingCode({
    required CloudOwnerSession session,
    required String restaurantId,
    required String appRole,
    required String displayName,
    String platform = 'android',
  }) async {
    final restaurant = _required(restaurantId, 'restaurantId');
    final role = appRole.trim().toLowerCase();
    final name = _required(displayName, 'displayName');
    final os = platform.trim().toLowerCase();
    if (!_uuid.hasMatch(restaurant) ||
        !{'billing', 'waiter', 'kitchen'}.contains(role) ||
        !{'android', 'ios', 'web', 'other'}.contains(os) || name.length > 80) {
      throw ArgumentError('Invalid restaurant, companion app role, platform or display name.');
    }
    final result = await _request({
      'action': 'create',
      'restaurant_id': restaurant,
      'app_role': role,
      'platform': os,
      'display_name': name,
    }, accessToken: session.accessToken);
    if (result is! Map<String, dynamic>) {
      throw const FormatException('Pairing code response is invalid.');
    }
    return CloudPosPairingCode.fromJson(result);
  }

  Future<ClaimedCloudPosDevice> claimPairingCode(
    String code, {
    required String expectedAppRole,
  }) async {
    final normalized = code.trim().toUpperCase();
    if (!RegExp(r'^[23456789ABCDEFGHJKLMNPQRSTUVWXYZ]{10}$').hasMatch(normalized)) {
      throw ArgumentError.value(code, 'code', 'Enter the 10-character pairing code.');
    }
    final role = expectedAppRole.trim().toLowerCase();
    if (!{'billing', 'waiter', 'kitchen'}.contains(role)) {
      throw ArgumentError.value(expectedAppRole, 'expectedAppRole', 'Unsupported companion app role.');
    }
    final result = await _request({
      'action': 'claim',
      'code': normalized,
      'expected_app_role': role,
    });
    if (result is! Map<String, dynamic>) {
      throw const FormatException('Paired device response is invalid.');
    }
    final device = ClaimedCloudPosDevice.fromJson(result);
    if (!_uuid.hasMatch(device.restaurantId) || !_uuid.hasMatch(device.deviceId) ||
        device.tokenVersion < 1 || !{'billing', 'waiter', 'kitchen'}.contains(device.appRole)) {
      throw const FormatException('Paired device details are invalid.');
    }
    return device;
  }

  /// Revokes a just-claimed credential when encrypted local persistence fails.
  /// The raw token is proof of possession; no owner session is required.
  Future<bool> abandonClaimedDevice({
    required String deviceId,
    required String token,
  }) async {
    final id = deviceId.trim();
    final secret = token.trim();
    if (!_uuid.hasMatch(id) || !RegExp(r'^[0-9a-fA-F]{64}$').hasMatch(secret)) {
      throw ArgumentError('Invalid claimed device credential.');
    }
    final result = await _request({
      'action': 'abandon',
      'device_id': id,
      'token': secret,
    });
    if (result is! Map<String, dynamic> || result['revoked'] is! bool) {
      throw const FormatException('Credential cleanup response is invalid.');
    }
    return result['revoked'] as bool;
  }

  void close() {
    if (_closed) return;
    _closed = true;
    _httpClient.close(force: true);
  }
}
