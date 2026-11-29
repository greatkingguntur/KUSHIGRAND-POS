import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import '../data/app_database.dart';
import 'lan_sync_transport.dart';

class TerminalConnectionConfig {
  const TerminalConnectionConfig({
    required this.masterUri,
    required this.deviceId,
    required this.pairingToken,
    required this.certificateFingerprint,
  });

  final Uri masterUri;
  final String deviceId;
  final String pairingToken;
  final String certificateFingerprint;

  Map<String, Object?> toJson() => {
    'master_uri': masterUri.toString(),
    'device_id': deviceId,
    'pairing_token': pairingToken,
    'certificate_fingerprint': certificateFingerprint,
  };

  factory TerminalConnectionConfig.fromJson(Map<String, dynamic> json) {
    final uri = Uri.parse(json['master_uri'] as String);
    final id = json['device_id'] as String;
    final token = json['pairing_token'] as String;
    final fingerprint = json['certificate_fingerprint'] as String;
    _validate(uri, id, token, fingerprint);
    return TerminalConnectionConfig(masterUri: uri, deviceId: id,
      pairingToken: token, certificateFingerprint: fingerprint);
  }

  static void _validate(Uri uri, String id, String token, String fingerprint) {
    if (!uri.hasAuthority || uri.host.isEmpty ||
        uri.scheme != 'https' ||
        uri.userInfo.isNotEmpty || uri.query.isNotEmpty || uri.fragment.isNotEmpty ||
        (uri.path.isNotEmpty && uri.path != '/')) {
      throw ArgumentError('Enter the HTTPS master address shown in Staff & permissions, including the port.');
    }
    final normalizedFingerprint = fingerprint.replaceAll(':', '');
    if (!RegExp(r'^[a-fA-F0-9]{64}$').hasMatch(normalizedFingerprint)) {
      throw ArgumentError('Enter the master tablet SHA-256 certificate fingerprint.');
    }
    if (!RegExp(r'^[a-fA-F0-9]{32}$').hasMatch(id)) {
      throw ArgumentError('The device ID is not valid.');
    }
    if (token.length < 32 || token.length > 128 ||
        !RegExp(r'^[A-Za-z0-9_-]+$').hasMatch(token)) {
      throw ArgumentError('The pairing token is not valid.');
    }
  }
}

/// Stores terminal credentials in Android Keystore-backed encrypted storage.
/// The raw token is never written to SQLite or ordinary preferences.
class TerminalConnectionSettings {
  TerminalConnectionSettings({
    FlutterSecureStorage? storage,
  }) : _storage = storage ?? const FlutterSecureStorage();

  static const _key = 'kushigrand.terminal.connection.v1';
  final FlutterSecureStorage _storage;

  Future<TerminalConnectionConfig?> read() async {
    final raw = await _storage.read(key: _key);
    if (raw == null || raw.isEmpty) return null;
    final decoded = jsonDecode(raw);
    if (decoded is! Map<String, dynamic>) {
      throw const FormatException('Saved terminal connection is invalid. Re-pair this device.');
    }
    // Older app versions stored an HTTP address and had no certificate pin.
    // Remove that obsolete pairing so it cannot be used as a downgrade path.
    if (decoded['certificate_fingerprint'] == null ||
        (decoded['master_uri'] is String &&
            (decoded['master_uri'] as String).startsWith('http://'))) {
      await _storage.delete(key: _key);
      return null;
    }
    return TerminalConnectionConfig.fromJson(decoded);
  }

  Future<void> pair({
    required AppDatabase database,
    required String masterAddress,
    required String deviceId,
    required String pairingToken,
    required String certificateFingerprint,
  }) async {
    final uri = Uri.tryParse(masterAddress.trim());
    if (uri == null) throw ArgumentError('Enter a valid master address.');
    TerminalConnectionConfig._validate(uri, deviceId.trim(), pairingToken.trim(), certificateFingerprint.trim());
    final config = TerminalConnectionConfig(
      masterUri: uri,
      deviceId: deviceId.trim(),
      pairingToken: pairingToken.trim(),
      certificateFingerprint: certificateFingerprint.replaceAll(':', '').toLowerCase(),
    );
    final client = LanSyncClient(
      masterUri: config.masterUri,
      deviceId: config.deviceId,
      pairingToken: config.pairingToken,
      certificateFingerprint: config.certificateFingerprint,
    );
    try {
      if (!await client.checkMaster()) {
        throw StateError('The master tablet did not respond with a supported sync protocol.');
      }
      if (!await client.validateCredentials()) {
        throw StateError('The master rejected this device ID or pairing token. Check the credentials or register this terminal again.');
      }
    } finally {
      client.close(force: true);
    }

    await _storage.write(key: _key, value: jsonEncode(config.toJson()));
    try {
      final db = await database.database;
      final now = DateTime.now().toUtc().millisecondsSinceEpoch;
      await db.transaction((txn) async {
      final existing = await txn.query('devices',
        columns: ['device_role'],
        where: 'id = ?', whereArgs: [config.deviceId], limit: 1);
      if (existing.isNotEmpty && existing.single['device_role'] != 'terminal') {
        throw StateError('This device ID conflicts with a local master device.');
      }
      await txn.update('devices', {'is_active': 0},
        where: 'is_active = 1 AND id != ?', whereArgs: [config.deviceId]);
      if (existing.isEmpty) {
        await txn.insert('devices', {
          'id': config.deviceId,
          'device_name': 'Paired POS terminal',
          'device_role': 'terminal',
          'pairing_token_hash': sha256.convert(utf8.encode(config.pairingToken)).toString(),
          'is_active': 1,
          'last_seen_utc_ms': now,
          'created_at_utc_ms': now,
        });
      } else {
        await txn.update('devices', {
          'is_active': 1,
          'pairing_token_hash': sha256.convert(utf8.encode(config.pairingToken)).toString(),
          'last_seen_utc_ms': now,
        }, where: 'id = ?', whereArgs: [config.deviceId]);
      }
      });
    } catch (_) {
      await _storage.delete(key: _key);
      rethrow;
    }
  }

  Future<void> disconnect() async {
    await _storage.delete(key: _key);
  }
}
).hasMatch(fingerprint.replaceAll(':', ''))) {
      throw ArgumentError('Enter the master tablet SHA-256 certificate fingerprint.');
    }
    if (!RegExp(r'^[a-fA-F0-9]{32}
      throw ArgumentError('The device ID is not valid.');
    }
    if (token.length < 32 || token.length > 128 ||
        !RegExp(r'^[A-Za-z0-9_-]+$').hasMatch(token)) {
      throw ArgumentError('The pairing token is not valid.');
    }
  }
}

/// Stores terminal credentials in Android Keystore-backed encrypted storage.
/// The raw token is never written to SQLite or ordinary preferences.
class TerminalConnectionSettings {
  TerminalConnectionSettings({
    FlutterSecureStorage? storage,
  }) : _storage = storage ?? const FlutterSecureStorage();

  static const _key = 'kushigrand.terminal.connection.v1';
  final FlutterSecureStorage _storage;

  Future<TerminalConnectionConfig?> read() async {
    final raw = await _storage.read(key: _key);
    if (raw == null || raw.isEmpty) return null;
    final decoded = jsonDecode(raw);
    if (decoded is! Map<String, dynamic>) {
      throw const FormatException('Saved terminal connection is invalid. Re-pair this device.');
    }
    return TerminalConnectionConfig.fromJson(decoded);
  }

  Future<void> pair({
    required AppDatabase database,
    required String masterAddress,
    required String deviceId,
    required String pairingToken,
  }) async {
    final uri = Uri.tryParse(masterAddress.trim());
    if (uri == null) throw ArgumentError('Enter a valid master address.');
    TerminalConnectionConfig._validate(uri, deviceId.trim(), pairingToken.trim());
    final config = TerminalConnectionConfig(
      masterUri: uri,
      deviceId: deviceId.trim(),
      pairingToken: pairingToken.trim(),
    );
    final client = LanSyncClient(
      masterUri: config.masterUri,
      deviceId: config.deviceId,
      pairingToken: config.pairingToken,
    );
    try {
      if (!await client.checkMaster()) {
        throw StateError('The master tablet did not respond with a supported sync protocol.');
      }
      if (!await client.validateCredentials()) {
        throw StateError('The master rejected this device ID or pairing token. Check the credentials or register this terminal again.');
      }
    } finally {
      client.close(force: true);
    }

    await _storage.write(key: _key, value: jsonEncode(config.toJson()));
    try {
      final db = await database.database;
      final now = DateTime.now().toUtc().millisecondsSinceEpoch;
      await db.transaction((txn) async {
      final existing = await txn.query('devices',
        columns: ['device_role'],
        where: 'id = ?', whereArgs: [config.deviceId], limit: 1);
      if (existing.isNotEmpty && existing.single['device_role'] != 'terminal') {
        throw StateError('This device ID conflicts with a local master device.');
      }
      await txn.update('devices', {'is_active': 0},
        where: 'is_active = 1 AND id != ?', whereArgs: [config.deviceId]);
      if (existing.isEmpty) {
        await txn.insert('devices', {
          'id': config.deviceId,
          'device_name': 'Paired POS terminal',
          'device_role': 'terminal',
          'pairing_token_hash': sha256.convert(utf8.encode(config.pairingToken)).toString(),
          'is_active': 1,
          'last_seen_utc_ms': now,
          'created_at_utc_ms': now,
        });
      } else {
        await txn.update('devices', {
          'is_active': 1,
          'pairing_token_hash': sha256.convert(utf8.encode(config.pairingToken)).toString(),
          'last_seen_utc_ms': now,
        }, where: 'id = ?', whereArgs: [config.deviceId]);
      }
      });
    } catch (_) {
      await _storage.delete(key: _key);
      rethrow;
    }
  }

  Future<void> disconnect() async {
    await _storage.delete(key: _key);
  }
}
).hasMatch(id)) {
      throw ArgumentError('The device ID is not valid.');
    }
    if (token.length < 32 || token.length > 128 ||
        !RegExp(r'^[A-Za-z0-9_-]+$').hasMatch(token)) {
      throw ArgumentError('The pairing token is not valid.');
    }
  }
}

/// Stores terminal credentials in Android Keystore-backed encrypted storage.
/// The raw token is never written to SQLite or ordinary preferences.
class TerminalConnectionSettings {
  TerminalConnectionSettings({
    FlutterSecureStorage? storage,
  }) : _storage = storage ?? const FlutterSecureStorage();

  static const _key = 'kushigrand.terminal.connection.v1';
  final FlutterSecureStorage _storage;

  Future<TerminalConnectionConfig?> read() async {
    final raw = await _storage.read(key: _key);
    if (raw == null || raw.isEmpty) return null;
    final decoded = jsonDecode(raw);
    if (decoded is! Map<String, dynamic>) {
      throw const FormatException('Saved terminal connection is invalid. Re-pair this device.');
    }
    return TerminalConnectionConfig.fromJson(decoded);
  }

  Future<void> pair({
    required AppDatabase database,
    required String masterAddress,
    required String deviceId,
    required String pairingToken,
  }) async {
    final uri = Uri.tryParse(masterAddress.trim());
    if (uri == null) throw ArgumentError('Enter a valid master address.');
    TerminalConnectionConfig._validate(uri, deviceId.trim(), pairingToken.trim());
    final config = TerminalConnectionConfig(
      masterUri: uri,
      deviceId: deviceId.trim(),
      pairingToken: pairingToken.trim(),
    );
    final client = LanSyncClient(
      masterUri: config.masterUri,
      deviceId: config.deviceId,
      pairingToken: config.pairingToken,
    );
    try {
      if (!await client.checkMaster()) {
        throw StateError('The master tablet did not respond with a supported sync protocol.');
      }
      if (!await client.validateCredentials()) {
        throw StateError('The master rejected this device ID or pairing token. Check the credentials or register this terminal again.');
      }
    } finally {
      client.close(force: true);
    }

    await _storage.write(key: _key, value: jsonEncode(config.toJson()));
    try {
      final db = await database.database;
      final now = DateTime.now().toUtc().millisecondsSinceEpoch;
      await db.transaction((txn) async {
      final existing = await txn.query('devices',
        columns: ['device_role'],
        where: 'id = ?', whereArgs: [config.deviceId], limit: 1);
      if (existing.isNotEmpty && existing.single['device_role'] != 'terminal') {
        throw StateError('This device ID conflicts with a local master device.');
      }
      await txn.update('devices', {'is_active': 0},
        where: 'is_active = 1 AND id != ?', whereArgs: [config.deviceId]);
      if (existing.isEmpty) {
        await txn.insert('devices', {
          'id': config.deviceId,
          'device_name': 'Paired POS terminal',
          'device_role': 'terminal',
          'pairing_token_hash': sha256.convert(utf8.encode(config.pairingToken)).toString(),
          'is_active': 1,
          'last_seen_utc_ms': now,
          'created_at_utc_ms': now,
        });
      } else {
        await txn.update('devices', {
          'is_active': 1,
          'pairing_token_hash': sha256.convert(utf8.encode(config.pairingToken)).toString(),
          'last_seen_utc_ms': now,
        }, where: 'id = ?', whereArgs: [config.deviceId]);
      }
      });
    } catch (_) {
      await _storage.delete(key: _key);
      rethrow;
    }
  }

  Future<void> disconnect() async {
    await _storage.delete(key: _key);
  }
}
