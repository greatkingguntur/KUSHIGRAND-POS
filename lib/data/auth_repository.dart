import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

import 'app_database.dart';

enum PosPermission {
  manageStaff,
  manageMenu,
  managePricesAndTax,
  approveMenuItems,
  deleteMenuItems,
  manageInventory,
  manageKitchenStations,
  takeOrders,
  viewOrders,
  viewTables,
  manageTables,
  sendKitchenOrders,
  viewBillAmounts,
  viewSalesAmounts,
  collectPayments,
  completeOrders,
  updateKitchenStatus,
}

class AuthenticatedUser {
  const AuthenticatedUser({
    required this.id,
    required this.displayName,
    required this.role,
    required this.permissions,
  });

  final String id;
  final String displayName;
  final String role;
  final Set<PosPermission> permissions;

  bool can(PosPermission permission) => permissions.contains(permission);
}

/// In-memory session only. A process restart requires the user to sign in again.
class AuthSession {
  AuthSession(this.user, {this.restaurantId, this.restaurantName});
  final AuthenticatedUser user;
  final String? restaurantId;
  final String? restaurantName;
  bool get isOwner => user.role == 'owner';
  bool can(PosPermission permission) => isOwner || user.can(permission);
}

class AuthRepository {
  AuthRepository(this._database);

  final AppDatabase _database;
  static const int _iterations = 120000;
  static const int _saltLength = 16;
  static const int _keyLength = 32;
  static const Map<String, Set<PosPermission>> _roleDefaults = {
    'owner': {
      PosPermission.manageStaff,
      PosPermission.manageMenu,
      PosPermission.managePricesAndTax,
      PosPermission.approveMenuItems,
      PosPermission.deleteMenuItems,
  PosPermission.manageInventory,
    },
    'manager': {PosPermission.manageMenu, PosPermission.takeOrders, PosPermission.viewOrders, PosPermission.viewTables, PosPermission.manageTables, PosPermission.sendKitchenOrders},
    'cashier': {
      PosPermission.takeOrders,
      PosPermission.viewOrders,
      PosPermission.viewTables,
      PosPermission.sendKitchenOrders,
      PosPermission.viewBillAmounts,
      PosPermission.collectPayments,
      PosPermission.completeOrders,
    },
    'server': {PosPermission.takeOrders, PosPermission.viewOrders, PosPermission.viewTables, PosPermission.sendKitchenOrders},
    'kitchen': {PosPermission.viewOrders, PosPermission.sendKitchenOrders, PosPermission.updateKitchenStatus},
  };

  static Set<PosPermission> defaultsFor(String role) =>
      Set.of(_roleDefaults[role] ?? const <PosPermission>{});

  static String _id() {
    final random = Random.secure();
    return List.generate(32, (_) => random.nextInt(16).toRadixString(16)).join();
  }

  static int _now() => DateTime.now().toUtc().millisecondsSinceEpoch;

  Future<bool> needsOwnerSetup() async {
    final db = await _database.database;
    final rows = await db.rawQuery('SELECT COUNT(*) AS count FROM users');
    return (rows.single['count'] as int) == 0;
  }

  Future<void> bootstrapOwner({
    required String displayName,
    required String pin,
  }) async {
    _validate(displayName, pin);
    final db = await _database.database;
    await db.transaction((txn) async {
      final rows = await txn.rawQuery('SELECT COUNT(*) AS count FROM users');
      if ((rows.single['count'] as int) != 0) {
        throw StateError('Owner setup has already been completed.');
      }
      final now = _now();
      await txn.insert('users', {
        'id': _id(),
        'display_name': displayName.trim(),
        'pin_hash': _hashPin(pin),
        'role': 'owner',
        'is_active': 1,
        'created_at_utc_ms': now,
        'updated_at_utc_ms': now,
      });
    });
  }

  Future<AuthSession> signIn({
    required String displayName,
    required String pin,
  }) async {
    final db = await _database.database;
    // Commit failures before raising the generic login error. A transaction
    // serializes concurrent LAN attempts and survives process restarts.
    final row = await db.transaction<Map<String, Object?>?>((txn) async {
      await txn.execute('CREATE TABLE IF NOT EXISTS pin_attempts (user_id TEXT PRIMARY KEY, failures INTEGER NOT NULL, until_ms INTEGER NOT NULL)');
      final rows = await txn.query('users',
          where: 'display_name = ? COLLATE NOCASE AND is_active = 1',
          whereArgs: [displayName.trim()], limit: 1);
      if (rows.isEmpty) return null;
      final user = rows.single;
      final id = user['id'];
      final attempts = await txn.query('pin_attempts', where: 'user_id = ?', whereArgs: [id]);
      final now = _now();
      if (attempts.isNotEmpty && (attempts.single['until_ms'] as int) > now) return null;
      Future<void> audit(String action) async {
        final event = _id();
        await txn.insert('audit_logs', {
          'id': event, 'entity_type': 'authentication', 'entity_id': event,
          'actor_user_id': action == 'pin_success' ? id : null,
          'details_json': jsonEncode({'subject': id}),
          'action': action, 'created_at_utc_ms': now,
        });
      }
      final stored = user['pin_hash'] as String?;
      if (stored == null || !_verifyPin(pin, stored)) {
        final count = attempts.isEmpty ? 1 : (attempts.single['failures'] as int) + 1;
        await audit(count >= 5 ? 'pin_lockout' : 'pin_failure');
        await txn.rawInsert('INSERT OR REPLACE INTO pin_attempts VALUES (?, ?, ?)',
            [id, count >= 5 ? 0 : count, count >= 5 ? now + 300000 : 0]);
        return null;
      }
      await audit('pin_success');
      await txn.delete('pin_attempts', where: 'user_id = ?', whereArgs: [id]);
      return user;
    });
    if (row == null) throw const AuthException('Invalid name or PIN.');
    final userId = row['id'] as String;
    final roleOverrides = await db.query(
      'staff_role_overrides',
      columns: ['role'],
      where: 'user_id = ?',
      whereArgs: [userId],
      limit: 1,
    );
    final effectiveRole = roleOverrides.isEmpty
        ? row['role'] as String
        : roleOverrides.single['role'] as String;
    final permissionRows = await db.query(
      'user_permissions',
      columns: ['permission', 'granted'],
      where: 'user_id = ?',
      whereArgs: [userId],
    );
    // A complete permission snapshot (including explicit denials) overrides role defaults.
    // Legacy accounts without permission rows continue to receive their role defaults.
    final permissions = <PosPermission>{};
    if (permissionRows.isEmpty) {
      permissions.addAll(_roleDefaults[effectiveRole] ?? const <PosPermission>{});
    } else {
      for (final permissionRow in permissionRows) {
        if (permissionRow['granted'] != 1) continue;
        for (final permission in PosPermission.values) {
          if (permission.name == permissionRow['permission']) permissions.add(permission);
        }
      }
    }
    final workspaceRows = await db.query(
      'restaurants', columns: ['id', 'name'],
      orderBy: 'created_at_utc_ms ASC', limit: 1,
    );
    final workspace = workspaceRows.isEmpty ? null : workspaceRows.single;
    return AuthSession(
      AuthenticatedUser(
        id: userId, displayName: row['display_name'] as String,
        role: effectiveRole, permissions: permissions,
      ),
      restaurantId: workspace?['id'] as String?,
      restaurantName: workspace?['name'] as String?,
    );
  }

  Future<String> createStaff({
    required AuthSession actor,
    required String displayName,
    required String pin,
    required String role,
    Set<PosPermission>? permissions,
  }) async {
    if (!actor.isOwner) throw const AuthException('Only the owner can manage staff.');
    _validate(displayName, pin);
    if (!_roleDefaults.containsKey(role) || role == 'owner') {
      throw ArgumentError('Choose a valid non-owner staff role.');
    }
    final db = await _database.database;
    final id = _id();
    final now = _now();
    await db.transaction((txn) async {
      final duplicates = await txn.query('users',
          columns: ['id'],
          where: 'display_name = ? COLLATE NOCASE',
          whereArgs: [displayName.trim()],
          limit: 1);
      if (duplicates.isNotEmpty) throw ArgumentError('A staff member with this name already exists.');
      await txn.insert('users', {
        'id': id,
        'display_name': displayName.trim(),
        'pin_hash': _hashPin(pin),
        'role': role == 'server' ? 'cashier' : role,
        'is_active': 1,
        'created_at_utc_ms': now,
        'updated_at_utc_ms': now,
      });
      if (role == 'server') {
        await txn.insert('staff_role_overrides', {
          'user_id': id,
          'role': 'server',
          'updated_at_utc_ms': now,
        });
      }
      final effectivePermissions = <PosPermission>{
        ...(_roleDefaults[role] ?? const <PosPermission>{}),
        ...?permissions,
      };
      // Store both grants and denials so role defaults cannot silently grant
      // actions that the owner left unchecked during staff creation.
      for (final permission in PosPermission.values) {
        await txn.insert('user_permissions', {
          'user_id': id,
          'permission': permission.name,
          'granted': effectivePermissions.contains(permission) ? 1 : 0,
          'updated_at_utc_ms': now,
        });
      }
      await txn.insert('audit_logs', {
        'id': _id(),
        'actor_user_id': actor.user.id,
        'action': 'staff_created',
        'entity_type': 'user',
        'entity_id': id,
        'details_json': jsonEncode({'role': role, 'permissions': effectivePermissions.map((e) => e.name).toList()}),
        'created_at_utc_ms': now,
      });
    });
    return id;
  }

  Future<void> updateStaffPermissions({
    required AuthSession actor,
    required String userId,
    required Set<PosPermission> permissions,
  }) async {
    if (!actor.isOwner) throw const AuthException('Only the owner can manage staff.');
    if (userId == actor.user.id) {
      throw StateError('Staff permissions cannot be changed on the owner account.');
    }
    if (permissions.contains(PosPermission.manageStaff)) {
      throw ArgumentError('Staff accounts cannot be granted owner-only staff management.');
    }
    final db = await _database.database;
    await db.transaction((txn) async {
      final members = await txn.query('users',
        columns: ['id'], where: "id = ? AND role != 'owner'", whereArgs: [userId], limit: 1);
      if (members.isEmpty) throw StateError('Staff account not found.');
      final previousRows = await txn.query('user_permissions',
        columns: ['permission'], where: 'user_id = ? AND granted = 1', whereArgs: [userId]);
      final previous = previousRows.map((row) => row['permission'] as String).toList()..sort();
      final updated = permissions.map((permission) => permission.name).toList()..sort();
      await txn.delete('user_permissions', where: 'user_id = ?', whereArgs: [userId]);
      final now = _now();
      for (final permission in PosPermission.values) {
        await txn.insert('user_permissions', {
          'user_id': userId,
          'permission': permission.name,
          'granted': permissions.contains(permission) ? 1 : 0,
          'updated_at_utc_ms': now,
        });
      }
      await txn.insert('audit_logs', {
        'id': _id(),
        'actor_user_id': actor.user.id,
        'action': 'staff_permissions_updated',
        'entity_type': 'user',
        'entity_id': userId,
        'details_json': jsonEncode({'previous': previous, 'granted': updated}),
        'created_at_utc_ms': now,
      });
    });
  }

  Future<void> setStaffActive({
    required AuthSession actor,
    required String userId,
    required bool active,
  }) async {
    if (!actor.isOwner) throw const AuthException('Only the owner can manage staff.');
    if (userId == actor.user.id && !active) {
      throw StateError('The owner cannot deactivate the currently signed-in account.');
    }
    final db = await _database.database;
    await db.transaction((txn) async {
      final changed = await txn.update('users', {
        'is_active': active ? 1 : 0,
        'updated_at_utc_ms': _now(),
      }, where: "id = ? AND role != 'owner'", whereArgs: [userId]);
      if (changed == 0) throw StateError('Staff account not found or cannot be changed.');
      await txn.insert('audit_logs', {
        'id': _id(),
        'actor_user_id': actor.user.id,
        'action': active ? 'staff_activated' : 'staff_deactivated',
        'entity_type': 'user',
        'entity_id': userId,
        'created_at_utc_ms': _now(),
      });
    });
  }

  Future<void> deleteStaff({
    required AuthSession actor,
    required String userId,
  }) async {
    if (!actor.isOwner) throw const AuthException('Only the owner can manage staff.');
    if (userId == actor.user.id) {
      throw StateError('The currently signed-in account cannot be deleted.');
    }
    final db = await _database.database;
    await db.transaction((txn) async {
      final members = await txn.query(
        'users',
        columns: ['id', 'display_name'],
        where: "id = ? AND role != 'owner'",
        whereArgs: [userId],
        limit: 1,
      );
      if (members.isEmpty) throw StateError('Staff account not found.');
      final name = members.first['display_name'] as String;
      final now = _now();
      await txn.insert('audit_logs', {
        'id': _id(),
        'actor_user_id': actor.user.id,
        'action': 'staff_deleted',
        'entity_type': 'user',
        'entity_id': userId,
        'details_json': jsonEncode({'display_name': name}),
        'created_at_utc_ms': now,
      });
      // Related operational records retain their history; user references use
      // ON DELETE SET NULL and permission/role rows cascade.
      await txn.delete('users', where: 'id = ?', whereArgs: [userId]);
    });
  }

  static void _validate(String name, String pin) {
    if (name.trim().isEmpty) throw ArgumentError('Name is required.');
    if (!RegExp(r'^\d{4,8}$').hasMatch(pin)) {
      throw ArgumentError('PIN must contain 4 to 8 digits.');
    }
  }

  static String _hashPin(String pin) {
    final random = Random.secure();
    final salt = Uint8List.fromList(
      List.generate(_saltLength, (_) => random.nextInt(256)),
    );
    final derived = _pbkdf2(utf8.encode(pin), salt, _iterations, _keyLength);
    final encoded = StringBuffer('pbkdf2_sha256')
      ..writeCharCode(36)
      ..write(_iterations)
      ..writeCharCode(36)
      ..write(_hex(salt))
      ..writeCharCode(36)
      ..write(_hex(derived));
    return encoded.toString();
  }

  static bool _verifyPin(String pin, String encoded) {
    final parts = encoded.split(r'$');
    if (parts.length != 4 || parts[0] != 'pbkdf2_sha256') return false;
    final iterations = int.tryParse(parts[1]);
    if (iterations == null || iterations < 100000 || iterations > 1000000) return false;
    try {
      final salt = _fromHex(parts[2]);
      final expected = _fromHex(parts[3]);
      if (salt.length != _saltLength || expected.length != _keyLength) return false;
      final actual = _pbkdf2(utf8.encode(pin), salt, iterations, _keyLength);
      var difference = 0;
      for (var i = 0; i < expected.length; i++) {
        difference |= expected[i] ^ actual[i];
      }
      return difference == 0;
    } on FormatException {
      return false;
    }
  }

  static Uint8List _pbkdf2(List<int> password, List<int> salt, int iterations, int length) {
    final hmac = Hmac(sha256, password);
    final output = BytesBuilder(copy: false);
    final blocks = (length / 32).ceil();
    for (var block = 1; block <= blocks; block++) {
      final counter = Uint8List(4)
        ..[0] = (block >> 24) & 0xff
        ..[1] = (block >> 16) & 0xff
        ..[2] = (block >> 8) & 0xff
        ..[3] = block & 0xff;
      var u = hmac.convert([...salt, ...counter]).bytes;
      final accumulator = Uint8List.fromList(u);
      for (var i = 1; i < iterations; i++) {
        u = hmac.convert(u).bytes;
        for (var j = 0; j < accumulator.length; j++) {
          accumulator[j] ^= u[j];
        }
      }
      output.add(accumulator);
    }
    return Uint8List.fromList(output.takeBytes().sublist(0, length));
  }

  static String _hex(List<int> bytes) =>
      bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();

  static Uint8List _fromHex(String value) {
    if (value.length.isOdd || !RegExp(r'^[0-9a-f]+$').hasMatch(value)) {
      throw const FormatException('Invalid hex.');
    }
    return Uint8List.fromList([
      for (var i = 0; i < value.length; i += 2)
        int.parse(value.substring(i, i + 2), radix: 16),
    ]);
  }
}

class AuthException implements Exception {
  const AuthException(this.message);
  final String message;
  @override
  String toString() => message;
}
