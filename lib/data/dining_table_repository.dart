import 'dart:convert';
import 'dart:math';

import 'package:sqflite/sqflite.dart';

import 'app_database.dart';
import 'auth_repository.dart';

class DiningTableRepository {
  DiningTableRepository(this.database);
  final AppDatabase database;

  static String _id() => List.generate(32, (_) => Random.secure().nextInt(16).toRadixString(16)).join();
  static int _now() => DateTime.now().toUtc().millisecondsSinceEpoch;

  Future<void> _requireOwner(Transaction txn, AuthSession actor) async {
    final rows = await txn.query('users', columns: ['role', 'is_active'],
      where: 'id = ?', whereArgs: [actor.user.id], limit: 1);
    if (rows.isEmpty || rows.single['is_active'] != 1) {
      throw const AuthException('Your account is inactive. Sign in again.');
    }
    if (rows.single['role'] != 'owner') {
      throw const AuthException('Only the owner can manage dining tables.');
    }
  }

  Future<List<Map<String, Object?>>> getTables() async {
    final db = await database.database;
    return db.rawQuery('''
      SELECT t.id, t.name, t.capacity, t.is_active, t.sort_order,
        o.id AS active_order_id, o.order_number AS active_order_number,
        o.total_paise AS active_order_total
      FROM dining_tables t
      LEFT JOIN orders o ON o.table_id = t.id
        AND o.status NOT IN ('completed', 'cancelled')
      ORDER BY t.sort_order, t.name
    ''');
  }

  Future<String> saveTable({required AuthSession actor, String? id,
    required String name, required int capacity}) async {
    final cleanName = name.trim();
    if (cleanName.isEmpty) throw ArgumentError('Enter a table name.');
    if (capacity < 1 || capacity > 50) throw ArgumentError('Capacity must be between 1 and 50.');
    final db = await database.database;
    return db.transaction((txn) async {
      await _requireOwner(txn, actor);
      final now = _now();
      final tableId = id ?? _id();
      final existing = await txn.query('dining_tables', where: 'id = ?', whereArgs: [tableId], limit: 1);
      if (existing.isEmpty) {
        await txn.insert('dining_tables', {'id': tableId, 'name': cleanName,
          'capacity': capacity, 'is_active': 1, 'sort_order': 0});
      } else {
        await txn.update('dining_tables', {'name': cleanName, 'capacity': capacity},
          where: 'id = ?', whereArgs: [tableId]);
      }
      await txn.insert('audit_logs', {'id': _id(), 'actor_user_id': actor.user.id,
        'action': existing.isEmpty ? 'dining_table_created' : 'dining_table_updated',
        'entity_type': 'dining_table', 'entity_id': tableId,
        'details_json': jsonEncode({'name': cleanName, 'capacity': capacity}),
        'created_at_utc_ms': now});
      await txn.insert('sync_queue', {'id': _id(), 'entity_type': 'dining_table',
        'entity_id': tableId, 'operation': 'upsert',
        'payload_json': jsonEncode({'id': tableId, 'name': cleanName, 'capacity': capacity, 'is_active': 1}),
        'idempotency_key': 'dining-table:$tableId:$now', 'status': 'pending',
        'attempt_count': 0, 'created_at_utc_ms': now, 'updated_at_utc_ms': now});
      return tableId;
    });
  }

  Future<void> setTableActive({required AuthSession actor, required String tableId,
    required bool active}) async {
    final db = await database.database;
    await db.transaction((txn) async {
      await _requireOwner(txn, actor);
      final rows = await txn.query('dining_tables', where: 'id = ?', whereArgs: [tableId], limit: 1);
      if (rows.isEmpty) throw StateError('Dining table not found.');
      if (!active) {
        final occupied = await txn.query('orders', columns: ['id'],
          where: "table_id = ? AND status NOT IN ('completed', 'cancelled')",
          whereArgs: [tableId], limit: 1);
        if (occupied.isNotEmpty) throw StateError('Complete or cancel the active order before deactivating this table.');
      }
      final now = _now();
      await txn.update('dining_tables', {'is_active': active ? 1 : 0},
        where: 'id = ?', whereArgs: [tableId]);
      await txn.insert('audit_logs', {'id': _id(), 'actor_user_id': actor.user.id,
        'action': active ? 'dining_table_activated' : 'dining_table_deactivated',
        'entity_type': 'dining_table', 'entity_id': tableId,
        'details_json': jsonEncode({'is_active': active}), 'created_at_utc_ms': now});
      await txn.insert('sync_queue', {'id': _id(), 'entity_type': 'dining_table',
        'entity_id': tableId, 'operation': 'upsert',
        'payload_json': jsonEncode({'id': tableId, 'is_active': active}),
        'idempotency_key': 'dining-table:$tableId:$now', 'status': 'pending',
        'attempt_count': 0, 'created_at_utc_ms': now, 'updated_at_utc_ms': now});
    });
  }

  Future<List<Map<String, Object?>>> getAvailableTables() async {
    final db = await database.database;
    return db.rawQuery('''
      SELECT t.id, t.name, t.capacity
      FROM dining_tables t
      WHERE t.is_active = 1 AND NOT EXISTS (
        SELECT 1 FROM orders o WHERE o.table_id = t.id
          AND o.status NOT IN ('completed', 'cancelled')
      )
      ORDER BY t.sort_order, t.name
    ''');
  }
}
