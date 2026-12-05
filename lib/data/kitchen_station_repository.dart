import 'dart:convert';
import 'dart:math';

import 'package:sqflite/sqflite.dart';

import 'app_database.dart';
import 'auth_repository.dart';

class KitchenStation {
  const KitchenStation({
    required this.id,
    required this.name,
    required this.isActive,
    required this.sortOrder,
    this.printerId,
  });

  final String id;
  final String name;
  final bool isActive;
  final int sortOrder;
  final String? printerId;

  factory KitchenStation.fromMap(Map<String, Object?> row) => KitchenStation(
        id: row['id']! as String,
        name: row['name']! as String,
        isActive: row['is_active'] == 1,
        sortOrder: row['sort_order']! as int,
        printerId: row['printer_id'] as String?,
      );
}

/// Station configuration is local to the master database and is replicated
/// through the existing database snapshot/sync mechanism.
class KitchenStationRepository {
  KitchenStationRepository(this._database);
  final AppDatabase _database;

  static String _id() {
    final random = Random.secure();
    return List.generate(32, (_) => random.nextInt(16).toRadixString(16)).join();
  }

  static int _now() => DateTime.now().toUtc().millisecondsSinceEpoch;

  Future<void> _authorize(Transaction txn, AuthSession actor) async {
    final users = await txn.query(
      'users',
      columns: ['role', 'is_active'],
      where: 'id = ?',
      whereArgs: [actor.user.id],
      limit: 1,
    );
    if (users.isEmpty || users.single['is_active'] != 1) {
      throw const AuthException('Your account is inactive or no longer exists. Sign in again.');
    }
    if (users.single['role'] == 'owner') return;
    final grants = await txn.query(
      'user_permissions',
      columns: ['granted'],
      where: 'user_id = ? AND permission = ?',
      whereArgs: [actor.user.id, PosPermission.manageKitchenStations.name],
      limit: 1,
    );
    if (grants.isEmpty || grants.single['granted'] != 1) {
      throw const AuthException('Permission denied: manageKitchenStations.');
    }
  }

  Future<void> _audit(
    Transaction txn,
    AuthSession actor,
    String action,
    String id,
    Map<String, Object?> details,
    int now,
  ) async {
    await txn.insert('audit_logs', {
      'id': _id(),
      'actor_user_id': actor.user.id,
      'action': action,
      'entity_type': 'kitchen_station',
      'entity_id': id,
      'details_json': jsonEncode(details),
      'created_at_utc_ms': now,
    });
  }

  Future<List<KitchenStation>> getStations({required AuthSession actor, bool activeOnly = false}) async {
    final db = await _database.database;
    return db.transaction((txn) async {
      final users = await txn.query('users', columns: ['role', 'is_active'],
        where: 'id = ?', whereArgs: [actor.user.id], limit: 1);
      if (users.isEmpty || users.single['is_active'] != 1) {
        throw const AuthException('Your account is inactive or no longer exists. Sign in again.');
      }
      if (users.single['role'] != 'owner') {
        final grants = await txn.query('user_permissions', columns: ['granted'],
          where: 'user_id = ? AND permission = ?',
          whereArgs: [actor.user.id, PosPermission.manageKitchenStations.name], limit: 1);
        if (grants.isEmpty || grants.single['granted'] != 1) {
          throw const AuthException('Permission denied: manageKitchenStations.');
        }
      }
      final rows = await txn.query('kitchen_stations',
        where: activeOnly ? 'is_active = 1' : null,
        orderBy: 'sort_order ASC, name COLLATE NOCASE ASC');
      return rows.map(KitchenStation.fromMap).toList();
    });
  }

  Future<String> saveStation({
    required AuthSession actor,
    String? id,
    required String name,
    String? printerId,
    int sortOrder = 0,
    bool isActive = true,
  }) async {
    final cleanName = name.trim();
    if (cleanName.isEmpty) throw ArgumentError('Kitchen station name is required.');
    if (cleanName.length > 80) throw ArgumentError('Kitchen station name must be 80 characters or fewer.');
    final stationId = id ?? _id();
    final now = _now();
    final db = await _database.database;
    await db.transaction((txn) async {
      await _authorize(txn, actor);
      final duplicate = await txn.query(
        'kitchen_stations',
        columns: ['id'],
        where: 'name = ? COLLATE NOCASE AND id != ?',
        whereArgs: [cleanName, stationId],
        limit: 1,
      );
      if (duplicate.isNotEmpty) throw ArgumentError('A kitchen station with this name already exists.');
      if (id == null) {
        await txn.insert('kitchen_stations', {
          'id': stationId,
          'name': cleanName,
          'printer_id': printerId?.trim().isEmpty ?? true ? null : printerId!.trim(),
          'is_active': isActive ? 1 : 0,
          'sort_order': sortOrder,
          'created_at_utc_ms': now,
          'updated_at_utc_ms': now,
        });
      } else {
        final changed = await txn.update('kitchen_stations', {
          'name': cleanName,
          'printer_id': printerId?.trim().isEmpty ?? true ? null : printerId!.trim(),
          'is_active': isActive ? 1 : 0,
          'sort_order': sortOrder,
          'updated_at_utc_ms': now,
        }, where: 'id = ?', whereArgs: [stationId]);
        if (changed == 0) throw StateError('Kitchen station no longer exists.');
        if (!isActive) {
          final assigned = await txn.rawQuery(
            'SELECT COUNT(*) AS count FROM menu_item_kitchen_stations WHERE station_id = ?',
            [stationId],
          );
          if ((assigned.single['count'] as int) > 0) {
            throw StateError('Reassign menu items before deactivating this kitchen station.');
          }
        }
      }
      await txn.insert('sync_queue', {
        'id': _id(), 'entity_type': 'kitchen_station', 'entity_id': stationId,
        'operation': 'upsert',
        'payload_json': jsonEncode({
          'id': stationId, 'name': cleanName,
          'printer_id': printerId?.trim().isEmpty ?? true ? null : printerId!.trim(),
          'is_active': isActive, 'sort_order': sortOrder,
          'created_at_utc_ms': id == null ? now : (await txn.query(
            'kitchen_stations', columns: ['created_at_utc_ms'],
            where: 'id = ?', whereArgs: [stationId], limit: 1)).single['created_at_utc_ms'],
          'updated_at_utc_ms': now,
        }),
        'idempotency_key': 'kitchen-station:$stationId:$now',
        'status': 'pending', 'attempt_count': 0,
        'created_at_utc_ms': now, 'updated_at_utc_ms': now,
      });
      await _audit(txn, actor, id == null ? 'kitchen_station_created' : 'kitchen_station_updated',
          stationId, {'name': cleanName, 'printer_id': printerId, 'is_active': isActive,
            'sort_order': sortOrder}, now);
    });
    return stationId;
  }

  Future<void> assignMenuItem({
    required AuthSession actor,
    required String menuItemId,
    required String stationId,
  }) async {
    final now = _now();
    final db = await _database.database;
    await db.transaction((txn) async {
      await _authorize(txn, actor);
      final station = await txn.query('kitchen_stations',
        columns: ['id'], where: 'id = ? AND is_active = 1',
        whereArgs: [stationId], limit: 1);
      if (station.isEmpty) throw StateError('Choose an active kitchen station.');
      final menu = await txn.query('menu_items', columns: ['id'],
        where: 'id = ?', whereArgs: [menuItemId], limit: 1);
      if (menu.isEmpty) throw StateError('Menu item no longer exists.');
      await txn.insert('menu_item_kitchen_stations', {
        'menu_item_id': menuItemId,
        'station_id': stationId,
        'updated_at_utc_ms': now,
      }, conflictAlgorithm: ConflictAlgorithm.replace);
      final menuSku = (await txn.query('menu_items', columns: ['sku'],
        where: 'id = ?', whereArgs: [menuItemId], limit: 1)).single['sku'] as String?;
      if (menuSku == null || menuSku.trim().isEmpty) {
        throw StateError('Menu item needs a shared SKU before its kitchen route can synchronize.');
      }
      await txn.insert('sync_queue', {
        'id': _id(), 'entity_type': 'menu_item_kitchen_station', 'entity_id': menuSku,
        'operation': 'upsert',
        'payload_json': jsonEncode({'sku': menuSku, 'station_id': stationId,
          'updated_at_utc_ms': now}),
        'idempotency_key': 'menu-kitchen-route:$menuSku:$stationId:$now',
        'status': 'pending', 'attempt_count': 0,
        'created_at_utc_ms': now, 'updated_at_utc_ms': now,
      });
      await _audit(txn, actor, 'menu_item_kitchen_station_assigned', menuItemId,
          {'station_id': stationId}, now);
    });
  }

  Future<void> _authorizeKitchenRead(Transaction txn, AuthSession actor) async {
    final users = await txn.query(
      'users',
      columns: ['role', 'is_active'],
      where: 'id = ?',
      whereArgs: [actor.user.id],
      limit: 1,
    );
    if (users.isEmpty || users.single['is_active'] != 1) {
      throw const AuthException('Your account is inactive or no longer exists. Sign in again.');
    }
    if (users.single['role'] == 'owner') return;
    final grants = await txn.query(
      'user_permissions',
      columns: ['granted'],
      where: 'user_id = ? AND permission = ?',
      whereArgs: [actor.user.id, PosPermission.viewOrders.name],
      limit: 1,
    );
    if (grants.isEmpty || grants.single['granted'] != 1) {
      throw const AuthException('Permission denied: viewOrders.');
    }
  }

  Future<KitchenStation?> getStationForMenuItem({
    required AuthSession actor,
    required String menuItemId,
  }) async {
    final db = await _database.database;
    final rows = await db.transaction((txn) async {
      await _authorizeKitchenRead(txn, actor);
      return txn.rawQuery('''
        SELECT s.* FROM menu_item_kitchen_stations m
        JOIN kitchen_stations s ON s.id = m.station_id
        WHERE m.menu_item_id = ? AND s.is_active = 1
        LIMIT 1
      ''', [menuItemId]);
    });
    return rows.isEmpty ? null : KitchenStation.fromMap(rows.single);
  }
}
