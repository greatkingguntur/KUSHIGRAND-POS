import 'dart:convert';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:sqflite/sqflite.dart';

import 'app_database.dart';
import 'auth_repository.dart';

class RegisteredDevice {
  const RegisteredDevice({required this.id, required this.name,
    required this.isActive, required this.createdAtUtcMs});
  final String id;
  final String name;
  final bool isActive;
  final int createdAtUtcMs;
}

/// Owner-controlled terminal pairing. The raw pairing credential is returned
/// only once; only its SHA-256 digest is stored on the master device.
class DeviceRepository {
  DeviceRepository(this._database);
  final AppDatabase _database;

  static String _id() {
    final random = Random.secure();
    return List.generate(32, (_) => random.nextInt(16).toRadixString(16)).join();
  }

  static String _token() {
    final random = Random.secure();
    final bytes = List<int>.generate(32, (_) => random.nextInt(256));
    return base64Url.encode(bytes).replaceAll('=', '');
  }

  static String tokenDigest(String token) => sha256.convert(utf8.encode(token)).toString();

  Future<void> _requireOwner(Transaction txn, AuthSession actor) async {
    final rows = await txn.query('users', columns: ['role', 'is_active'],
      where: 'id = ?', whereArgs: [actor.user.id], limit: 1);
    if (rows.isEmpty || rows.single['is_active'] != 1 || rows.single['role'] != 'owner') {
      throw const AuthException('Only an active owner can manage device pairing.');
    }
  }

  Future<({String deviceId, String pairingToken})> registerTerminal({
    required AuthSession actor,
    required String deviceName,
  }) async {
    final name = deviceName.trim();
    if (name.isEmpty || name.length > 80) {
      throw ArgumentError('Device name must contain 1 to 80 characters.');
    }
    final db = await _database.database;
    final id = _id();
    final token = _token();
    final now = DateTime.now().toUtc().millisecondsSinceEpoch;
    await db.transaction((txn) async {
      await _requireOwner(txn, actor);
      final duplicate = await txn.query('devices', columns: ['id'],
        where: 'device_name = ? COLLATE NOCASE AND device_role = ? AND is_active = 1',
        whereArgs: [name, 'terminal'], limit: 1);
      if (duplicate.isNotEmpty) throw ArgumentError('An active terminal already uses this name.');
      await txn.insert('devices', {
        'id': id, 'device_name': name, 'device_role': 'terminal',
        'pairing_token_hash': tokenDigest(token), 'is_active': 1,
        'last_seen_utc_ms': null, 'created_at_utc_ms': now,
      });
      await txn.insert('audit_logs', {
        'id': _id(), 'actor_user_id': actor.user.id,
        'action': 'terminal_device_registered', 'entity_type': 'device',
        'entity_id': id, 'details_json': jsonEncode({'device_name': name}),
        'created_at_utc_ms': now,
      });
    });
    return (deviceId: id, pairingToken: token);
  }

  Future<void> revokeTerminal({required AuthSession actor, required String deviceId}) async {
    final db = await _database.database;
    final now = DateTime.now().toUtc().millisecondsSinceEpoch;
    await db.transaction((txn) async {
      await _requireOwner(txn, actor);
      final rows = await txn.query('devices', columns: ['device_name'],
        where: "id = ? AND device_role = 'terminal' AND is_active = 1",
        whereArgs: [deviceId], limit: 1);
      if (rows.isEmpty) throw StateError('Active terminal device not found.');
      await txn.update('devices', {
        'is_active': 0, 'pairing_token_hash': null,
      }, where: 'id = ?', whereArgs: [deviceId]);
      await txn.insert('audit_logs', {
        'id': _id(), 'actor_user_id': actor.user.id,
        'action': 'terminal_device_revoked', 'entity_type': 'device',
        'entity_id': deviceId,
        'details_json': jsonEncode({'device_name': rows.single['device_name']}),
        'created_at_utc_ms': now,
      });
    });
  }


  /// Permanently removes a revoked terminal. Active terminals must be revoked
  /// first so their credential is invalidated before the record is deleted.
  Future<void> deleteRevokedTerminal({
    required AuthSession actor,
    required String deviceId,
  }) async {
    final db = await _database.database;
    final now = DateTime.now().toUtc().millisecondsSinceEpoch;
    await db.transaction((txn) async {
      await _requireOwner(txn, actor);
      final rows = await txn.query('devices',
        columns: ['device_name', 'is_active'],
        where: "id = ? AND device_role = 'terminal'",
        whereArgs: [deviceId], limit: 1);
      if (rows.isEmpty) throw StateError('Terminal device not found.');
      if (rows.single['is_active'] == 1) {
        throw StateError('Revoke the terminal before deleting its record.');
      }
      await txn.insert('audit_logs', {
        'id': _id(), 'actor_user_id': actor.user.id,
        'action': 'terminal_device_deleted', 'entity_type': 'device',
        'entity_id': deviceId,
        'details_json': jsonEncode({'device_name': rows.single['device_name']}),
        'created_at_utc_ms': now,
      });
      await txn.delete('devices', where: 'id = ?', whereArgs: [deviceId]);
    });
  }

  Future<List<RegisteredDevice>> getTerminals({required AuthSession actor}) async {
    final db = await _database.database;
    return db.transaction((txn) async {
      await _requireOwner(txn, actor);
      final rows = await txn.query('devices',
        where: "device_role = 'terminal'",
        orderBy: 'created_at_utc_ms DESC');
      return rows.map((row) => RegisteredDevice(
        id: row['id'] as String, name: row['device_name'] as String,
        isActive: row['is_active'] == 1,
        createdAtUtcMs: row['created_at_utc_ms'] as int,
      )).toList();
    });
  }
}
