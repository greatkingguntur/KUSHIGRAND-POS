import 'dart:convert';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';

/// Small abstraction keeps credential lifecycle tests independent of plugins.
abstract interface class CloudSecureKeyValueStore {
  Future<String?> read(String key);
  Future<void> write(String key, String value);
  Future<void> delete(String key);
}

class FlutterCloudSecureKeyValueStore implements CloudSecureKeyValueStore {
  FlutterCloudSecureKeyValueStore({FlutterSecureStorage? storage})
      : _storage = storage ?? const FlutterSecureStorage();

  final FlutterSecureStorage _storage;

  @override
  Future<String?> read(String key) => _storage.read(key: key);

  @override
  Future<void> write(String key, String value) =>
      _storage.write(key: key, value: value);

  @override
  Future<void> delete(String key) => _storage.delete(key: key);
}

class StoredCloudOwnerCredentials {
  const StoredCloudOwnerCredentials({
    required this.refreshToken,
    required this.userId,
    required this.email,
  });

  final String refreshToken;
  final String userId;
  final String email;
}

class StoredCloudDeviceCredential {
  const StoredCloudDeviceCredential({
    required this.restaurantId,
    required this.deviceId,
    required this.token,
    required this.tokenVersion,
  });

  final String restaurantId;
  final String deviceId;
  final String token;
  final int tokenVersion;
}

/// Persists only long-lived cloud credentials in encrypted platform storage.
///
/// Access tokens are intentionally not persisted: callers refresh them from
/// the owner's refresh token. Device tokens are stored only here, never in
/// SQLite, ordinary preferences, logs, or pairing UI state.
class CloudTerminalSecureStore {
  CloudTerminalSecureStore({CloudSecureKeyValueStore? store})
      : _store = store ?? FlutterCloudSecureKeyValueStore();

  static const _ownerKey = 'funtastik.cloud.owner.refresh.v1';
  static const _deviceKey = 'funtastik.cloud.device.credential.v1';
  static const _deviceBlockedKey = 'funtastik.cloud.device.blocked.v1';

  final CloudSecureKeyValueStore _store;

  static String _required(String value, String field, {int max = 4096}) {
    final clean = value.trim();
    if (clean.isEmpty || clean.length > max) {
      throw ArgumentError.value(value, field, 'A valid value is required.');
    }
    return clean;
  }

  static bool _isUuid(String value) => RegExp(
        r'^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$',
      ).hasMatch(value);

  Future<void> saveOwnerCredentials({
    required String refreshToken,
    required String userId,
    required String email,
  }) async {
    final token = _required(refreshToken, 'refreshToken');
    final id = _required(userId, 'userId', max: 64);
    final cleanEmail = _required(email, 'email', max: 254).toLowerCase();
    if (!_isUuid(id) || !RegExp(r'^[^\s@]+@[^\s@]+\.[^\s@]+$').hasMatch(cleanEmail)) {
      throw ArgumentError('Owner identity is invalid.');
    }
    await _store.write(_ownerKey, jsonEncode({
      'version': 1,
      'refresh_token': token,
      'user_id': id,
      'email': cleanEmail,
    }));
  }

  Future<StoredCloudOwnerCredentials?> readOwnerCredentials() async {
    final raw = await _store.read(_ownerKey);
    if (raw == null || raw.isEmpty) return null;
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map<String, dynamic> ||
          decoded['version'] != 1 ||
          decoded['refresh_token'] is! String ||
          decoded['user_id'] is! String ||
          decoded['email'] is! String ||
          !_isUuid(decoded['user_id'] as String)) {
        throw const FormatException('Stored cloud owner credentials are invalid.');
      }
      return StoredCloudOwnerCredentials(
        refreshToken: _required(decoded['refresh_token'] as String, 'refreshToken'),
        userId: decoded['user_id'] as String,
        email: decoded['email'] as String,
      );
    } on FormatException {
      await clearOwnerCredentials();
      return null;
    } on ArgumentError {
      await clearOwnerCredentials();
      return null;
    }
  }

  Future<void> saveDeviceCredential({
    required String restaurantId,
    required String deviceId,
    required String token,
    required int tokenVersion,
  }) async {
    final restaurant = _required(restaurantId, 'restaurantId', max: 64);
    final device = _required(deviceId, 'deviceId', max: 64);
    final secret = _required(token, 'token', max: 256);
    if (!_isUuid(restaurant) || !_isUuid(device) ||
        secret.length < 64 || tokenVersion < 1) {
      throw ArgumentError('Cloud device credential is invalid.');
    }
    await _store.write(_deviceKey, jsonEncode({
      'version': 1,
      'restaurant_id': restaurant,
      'device_id': device,
      'token': secret,
      'token_version': tokenVersion,
    }));
    // A newly issued credential is the explicit recovery path from a blocked
    // terminal. Never keep an old authentication failure across re-enrollment.
    await clearDeviceCredentialBlock();
  }

  Future<StoredCloudDeviceCredential?> readDeviceCredential() async {
    final raw = await _store.read(_deviceKey);
    if (raw == null || raw.isEmpty) return null;
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map<String, dynamic> ||
          decoded['version'] != 1 ||
          decoded['restaurant_id'] is! String ||
          decoded['device_id'] is! String ||
          decoded['token'] is! String ||
          decoded['token_version'] is! int ||
          !_isUuid(decoded['restaurant_id'] as String) ||
          !_isUuid(decoded['device_id'] as String) ||
          (decoded['token'] as String).length < 64 ||
          (decoded['token_version'] as int) < 1) {
        throw const FormatException('Stored cloud device credentials are invalid.');
      }
      return StoredCloudDeviceCredential(
        restaurantId: decoded['restaurant_id'] as String,
        deviceId: decoded['device_id'] as String,
        token: decoded['token'] as String,
        tokenVersion: decoded['token_version'] as int,
      );
    } on FormatException {
      await clearDeviceCredential();
      return null;
    }
  }

  Future<void> markDeviceCredentialBlocked(String reason) async {
    final cleanReason = reason.trim();
    await _store.write(_deviceBlockedKey, jsonEncode({
      'version': 1,
      'reason': cleanReason.isEmpty ? 'cloud_access_denied' : cleanReason,
      'blocked_at_utc': DateTime.now().toUtc().toIso8601String(),
    }));
  }

  Future<String?> readDeviceCredentialBlockReason() async {
    final raw = await _store.read(_deviceBlockedKey);
    if (raw == null || raw.isEmpty) return null;
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map<String, dynamic> ||
          decoded['version'] != 1 || decoded['reason'] is! String) {
        throw const FormatException('Stored cloud access state is invalid.');
      }
      return _required(decoded['reason'] as String, 'reason', max: 128);
    } on FormatException {
      await clearDeviceCredentialBlock();
      return null;
    } on ArgumentError {
      await clearDeviceCredentialBlock();
      return null;
    }
  }

  Future<bool> isDeviceCredentialBlocked() async =>
      await readDeviceCredentialBlockReason() != null;

  Future<void> clearDeviceCredentialBlock() => _store.delete(_deviceBlockedKey);

  Future<void> clearOwnerCredentials() => _store.delete(_ownerKey);

  Future<void> clearDeviceCredential() async {
    await _store.delete(_deviceKey);
    await clearDeviceCredentialBlock();
  }

  Future<void> clearAll() async {
    await clearDeviceCredential();
    await clearOwnerCredentials();
  }
}
