import 'dart:convert';
import 'dart:math';

import 'package:sqflite/sqflite.dart';

import 'app_database.dart';
import 'auth_repository.dart';

class StockRepository {
  StockRepository(this._database);
  final AppDatabase _database;

  static String _id() {
    final random = Random.secure();
    return List.generate(32, (_) => random.nextInt(16).toRadixString(16)).join();
  }

  static int _now() => DateTime.now().toUtc().millisecondsSinceEpoch;

  Future<void> _authorize(Transaction txn, AuthSession actor) async {
    final users = await txn.query('users', columns: ['is_active'],
      where: 'id = ?', whereArgs: [actor.user.id], limit: 1);
    if (users.isEmpty || users.single['is_active'] != 1) {
      throw const AuthException('Your account is inactive or no longer exists. Sign in again.');
    }
    if (!actor.can(PosPermission.manageInventory)) {
      throw const AuthException('You do not have permission to manage inventory.');
    }
  }

  Future<void> _authorizeRead(AuthSession actor) async {
    if (!actor.can(PosPermission.manageInventory)) {
      throw const AuthException('You do not have permission to view inventory.');
    }
    final db = await _database.database;
    final users = await db.query('users', columns: ['is_active'],
      where: 'id = ?', whereArgs: [actor.user.id], limit: 1);
    if (users.isEmpty || users.single['is_active'] != 1) {
      throw const AuthException('Your account is inactive or no longer exists. Sign in again.');
    }
  }

  Future<List<Map<String, Object?>>> getInventory({
    required AuthSession actor, bool lowStockOnly = false
  }) async {
    await _authorizeRead(actor);
    final db = await _database.database;
    return db.rawQuery('''
      SELECT id, name, sku, inventory_enabled, stock_quantity_milli,
        low_stock_threshold_milli, is_available
      FROM menu_items
      WHERE inventory_enabled = 1
        ${lowStockOnly ? 'AND stock_quantity_milli <= low_stock_threshold_milli' : ''}
      ORDER BY name COLLATE NOCASE
    ''');
  }

  /// Enables tracking and records an opening balance exactly once per key.
  Future<void> enableTracking({
    required AuthSession actor,
    required String menuItemId,
    required int openingQuantityMilli,
    required int lowStockThresholdMilli,
    required String idempotencyKey,
  }) async {
    if (openingQuantityMilli < 0 || lowStockThresholdMilli < 0) {
      throw ArgumentError('Stock quantities cannot be negative.');
    }
    final key = idempotencyKey.trim();
    if (key.isEmpty) throw ArgumentError('An idempotency key is required.');
    final db = await _database.database;
    await db.transaction((txn) async {
      await _authorize(txn, actor);
      final prior = await txn.query('stock_movements',
        where: 'idempotency_key = ?', whereArgs: [key], limit: 1);
      if (prior.isNotEmpty) return;
      final rows = await txn.query('menu_items', where: 'id = ?',
        whereArgs: [menuItemId], limit: 1);
      if (rows.isEmpty) throw StateError('Menu item not found.');
      if (rows.single['inventory_enabled'] == 1) {
        throw StateError('Inventory tracking is already enabled for this item.');
      }
      final now = _now();
      await txn.update('menu_items', {
        'inventory_enabled': 1,
        'stock_quantity_milli': openingQuantityMilli,
        'low_stock_threshold_milli': lowStockThresholdMilli,
        'updated_at_utc_ms': now,
      }, where: 'id = ?', whereArgs: [menuItemId]);
      if (openingQuantityMilli > 0) {
        await _insertMovement(txn, menuItemId: menuItemId,
          sku: rows.single['sku'] as String?, type: 'opening',
          delta: openingQuantityMilli, after: openingQuantityMilli,
          key: key, reason: 'Opening stock', actorId: actor.user.id, now: now);
      }
      await _audit(txn, actor, menuItemId, 'inventory_tracking_enabled',
        {'opening_quantity_milli': openingQuantityMilli,
         'low_stock_threshold_milli': lowStockThresholdMilli}, now);
    });
  }

  /// Positive quantity adds stock; negative quantity removes stock.
  Future<int> adjustStock({
    required AuthSession actor,
    required String menuItemId,
    required int quantityDeltaMilli,
    required String reason,
    required String idempotencyKey,
  }) async {
    if (quantityDeltaMilli == 0) throw ArgumentError('Stock adjustment cannot be zero.');
    final cleanReason = reason.trim();
    if (cleanReason.isEmpty) throw ArgumentError('Enter a reason for the stock adjustment.');
    if (cleanReason.length > 500) throw ArgumentError('Stock adjustment reason must be 500 characters or fewer.');
    final key = idempotencyKey.trim();
    if (key.isEmpty) throw ArgumentError('An idempotency key is required.');
    final db = await _database.database;
    return db.transaction((txn) async {
      await _authorize(txn, actor);
      final prior = await txn.query('stock_movements',
        where: 'idempotency_key = ?', whereArgs: [key], limit: 1);
      if (prior.isNotEmpty) {
        final row = prior.single;
        if (row['menu_item_id'] != menuItemId || row['quantity_delta_milli'] != quantityDeltaMilli) {
          throw StateError('This idempotency key was already used for a different stock movement.');
        }
        return row['stock_after_milli'] as int;
      }
      final rows = await txn.query('menu_items', where: 'id = ? AND inventory_enabled = 1',
        whereArgs: [menuItemId], limit: 1);
      if (rows.isEmpty) throw StateError('Inventory tracking is not enabled for this menu item.');
      final current = rows.single['stock_quantity_milli'] as int;
      final updated = current + quantityDeltaMilli;
      if (updated < 0) throw StateError('Insufficient stock. Available quantity is ${current / 1000}.');
      final now = _now();
      await txn.update('menu_items', {'stock_quantity_milli': updated, 'updated_at_utc_ms': now},
        where: 'id = ?', whereArgs: [menuItemId]);
      await _insertMovement(txn, menuItemId: menuItemId,
        sku: rows.single['sku'] as String?,
        type: quantityDeltaMilli > 0 ? 'restock' : 'adjustment',
        delta: quantityDeltaMilli, after: updated, key: key,
        reason: cleanReason, actorId: actor.user.id, now: now);
      await _audit(txn, actor, menuItemId, 'stock_adjusted',
        {'delta_milli': quantityDeltaMilli, 'stock_after_milli': updated, 'reason': cleanReason}, now);
      return updated;
    });
  }

  Future<List<Map<String, Object?>>> getMovementHistory(
    String menuItemId, {required AuthSession actor}
  ) async {
    await _authorizeRead(actor);
    final db = await _database.database;
    return db.query('stock_movements', where: 'menu_item_id = ?',
      whereArgs: [menuItemId], orderBy: 'created_at_utc_ms DESC');
  }

  Future<void> _insertMovement(Transaction txn, {
    required String menuItemId, required String? sku,
    required String type, required int delta,
    required int after, required String key, required String reason,
    required String actorId, required int now,
  }) async {
    await txn.insert('stock_movements', {
      'id': _id(), 'menu_item_id': menuItemId, 'movement_type': type,
      'quantity_delta_milli': delta, 'stock_after_milli': after,
      'idempotency_key': key, 'reason': reason, 'actor_user_id': actorId,
      'created_at_utc_ms': now,
    });
    // Opening balances are local setup, not additive sync events. Sending
    // them from several terminals could multiply the master's opening stock.
    if (type == 'restock' || type == 'adjustment') {
      await txn.insert('sync_queue', {
        'id': _id(), 'entity_type': 'stock_movement', 'entity_id': key,
        'operation': 'upsert',
        'payload_json': jsonEncode({'sku': sku, 'movement_type': type,
          'quantity_delta_milli': delta, 'stock_after_milli': after,
          'idempotency_key': key, 'reason': reason, 'created_at_utc_ms': now}),
        'idempotency_key': 'stock:$key', 'status': 'pending', 'attempt_count': 0,
        'created_at_utc_ms': now, 'updated_at_utc_ms': now,
      });
    }
  }

  Future<void> _audit(Transaction txn, AuthSession actor, String itemId,
      String action, Map<String, Object?> details, int now) async {
    await txn.insert('audit_logs', {
      'id': _id(), 'actor_user_id': actor.user.id, 'action': action,
      'entity_type': 'menu_item', 'entity_id': itemId,
      'details_json': jsonEncode(details), 'created_at_utc_ms': now,
    });
  }
}
