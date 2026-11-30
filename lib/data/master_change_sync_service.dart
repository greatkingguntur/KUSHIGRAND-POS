import 'dart:math';

import 'package:sqflite/sqflite.dart';

import '../services/lan_sync_transport.dart';
import 'app_database.dart';
import 'master_change_cursor_repository.dart';

/// Pulls one authenticated page of master changes and applies it locally.
///
/// Business changes are committed before the durable cursor advances. If the
/// process dies between those operations, the page is replayed; movement
/// idempotency keys and recipe/ingredient timestamps make that replay safe.
class MasterChangeSyncService {
  MasterChangeSyncService({
    required AppDatabase database,
    required MasterChangeFeedClient client,
    required String masterIdentity,
    required String localDeviceId,
  })  : _database = database,
        _client = client,
        _masterIdentity = masterIdentity,
        _localDeviceId = localDeviceId;

  final AppDatabase _database;
  final MasterChangeFeedClient _client;
  final String _masterIdentity;
  final String _localDeviceId;

  Future<MasterChangeSyncResult> syncOnce({int pageSize = 100}) async {
    if (_masterIdentity.trim().isEmpty) {
      throw ArgumentError('A stable master identity is required.');
    }
    final cursors = MasterChangeCursorRepository(_database);
    final current = await cursors.read(_masterIdentity);
    final page = await _client.fetchMasterChanges(
      afterSequence: current,
      limit: pageSize,
    );
    if (page.changes.isEmpty) {
      if (page.nextCursor != current) {
        throw const FormatException('An empty master page cannot advance the cursor.');
      }
      return MasterChangeSyncResult(applied: 0, cursor: current);
    }
    if (page.changes.length > pageSize || page.nextCursor <= current) {
      throw const FormatException('Master page exceeds its requested size or does not advance its sequence.');
    }
    // The feed is an append-only AUTOINCREMENT log. Require a complete,
    // strictly ordered page so a malformed/truncated response cannot move
    // the cursor past changes this terminal never received.
    var expectedSequence = current + 1;
    for (final change in page.changes) {
      final sequence = change['sequence'];
      if (sequence is! int || sequence != expectedSequence) {
        throw const FormatException('Master change page contains a missing, duplicate, or out-of-order sequence.');
      }
      expectedSequence++;
    }
    if (page.nextCursor != expectedSequence - 1) {
      throw const FormatException('Master page cursor does not match its final event.');
    }

    final db = await _database.database;
    await db.transaction((txn) async {
      for (final change in page.changes) {
        await _applyChange(txn, change);
      }
    });

    // Deliberately separate from the business transaction: replay after a
    // crash is safe, while advancing before applying could permanently skip data.
    await cursors.advance(
      masterDeviceId: _masterIdentity,
      expectedCurrent: current,
      nextSequence: page.nextCursor,
    );
    return MasterChangeSyncResult(
      applied: page.changes.length,
      cursor: page.nextCursor,
    );
  }

  Future<void> _applyChange(
    Transaction txn,
    Map<String, Object?> event,
  ) async {
    final type = event['entity_type'];
    final entityId = event['entity_id'];
    final source = event['source_device_id'];
    final payload = event['payload'];
    if (type is! String || entityId is! String || entityId.isEmpty ||
        source is! String || source.isEmpty || payload is! Map) {
      throw const FormatException('Master change is missing required event fields.');
    }
    // This terminal already committed its own event locally before queuing it.
    // Reapplying its echoed master-feed copy would double-count stock.
    if (source == _localDeviceId) return;
    final data = Map<String, dynamic>.from(payload);
    switch (type) {
      case 'ingredient':
        await _applyIngredient(txn, entityId, data);
        break;
      case 'ingredient_movement':
        await _applyMovement(txn, entityId, source, data);
        break;
      case 'recipe':
        await _applyRecipe(txn, entityId, source, data);
        break;
      default:
        throw FormatException('Unsupported master change type: $type');
    }
  }

  Future<void> _applyIngredient(
    Transaction txn,
    String entityId,
    Map<String, dynamic> data,
  ) async {
    final id = data['id'];
    final name = data['name'];
    final unit = data['unit_code'];
    final threshold = data['low_stock_threshold_milli'];
    final active = data['is_active'];
    final created = data['created_at_utc_ms'];
    final updated = data['updated_at_utc_ms'];
    if (id is! String || id != entityId || name is! String ||
        name.trim().isEmpty || name.length > 120 ||
        !const {'g', 'ml', 'each'}.contains(unit) ||
        threshold is! int || threshold < 0 || active is! bool ||
        updated is! int || updated <= 0 ||
        (created != null && (created is! int || created <= 0))) {
      throw const FormatException('Master ingredient definition is invalid.');
    }
    final rows = await txn.query('ingredients',
      where: 'id = ?', whereArgs: [id], limit: 1);
    if (rows.isEmpty) {
      await txn.insert('ingredients', {
        'id': id, 'name': name.trim(), 'unit_code': unit,
        'stock_quantity_milli': 0,
        'low_stock_threshold_milli': threshold,
        'is_active': active ? 1 : 0,
        'created_at_utc_ms': created ?? updated,
        'updated_at_utc_ms': updated,
      });
      return;
    }
    final current = rows.single;
    if (current['unit_code'] != unit) {
      throw StateError('A synchronized ingredient unit cannot be changed.');
    }
    if (updated > (current['updated_at_utc_ms'] as int)) {
      await txn.update('ingredients', {
        'name': name.trim(),
        'low_stock_threshold_milli': threshold,
        'is_active': active ? 1 : 0,
        'updated_at_utc_ms': updated,
      }, where: 'id = ?', whereArgs: [id]);
    }
  }

  Future<void> _applyMovement(
    Transaction txn,
    String entityId,
    String source,
    Map<String, dynamic> data,
  ) async {
    final ingredientId = data['ingredient_id'];
    final type = data['movement_type'];
    final delta = data['quantity_delta_milli'];
    final key = data['idempotency_key'];
    final reason = data['reason'];
    final created = data['created_at_utc_ms'];
    if (ingredientId is! String || ingredientId.isEmpty ||
        !const {'opening', 'restock', 'adjustment', 'recipe_sale', 'recipe_sale_void'}.contains(type) ||
        delta is! int || delta == 0 || key is! String || key.isEmpty ||
        key != entityId || reason is! String || reason.trim().isEmpty ||
        reason.length > 500 || created is! int || created <= 0) {
      throw const FormatException('Master ingredient movement is invalid.');
    }
    final localKey = 'master:$source:$key';
    final prior = await txn.query('ingredient_movements',
      where: 'idempotency_key = ?', whereArgs: [localKey], limit: 1);
    if (prior.isNotEmpty) {
      final row = prior.single;
      if (row['ingredient_id'] != ingredientId ||
          row['movement_type'] != type ||
          row['quantity_delta_milli'] != delta) {
        throw StateError('A replayed master movement conflicts with local history.');
      }
      return;
    }
    final ingredients = await txn.query('ingredients',
      where: 'id = ?', whereArgs: [ingredientId], limit: 1);
    if (ingredients.isEmpty) {
      throw StateError('Master ingredient must arrive before its movements.');
    }
    final next = (ingredients.single['stock_quantity_milli'] as int) + delta;
    if (next < 0) {
      throw StateError('Master movement would make terminal ingredient stock negative.');
    }
    await txn.update('ingredients', {
      'stock_quantity_milli': next,
      'updated_at_utc_ms': created > (ingredients.single['updated_at_utc_ms'] as int)
          ? created : ingredients.single['updated_at_utc_ms'],
    }, where: 'id = ?', whereArgs: [ingredientId]);
    await txn.insert('ingredient_movements', {
      'id': _id(), 'ingredient_id': ingredientId,
      'movement_type': type, 'quantity_delta_milli': delta,
      'stock_after_milli': next,
      'reference_id': data['reference_id'] == null ? null : 'master:$source:${data['reference_id']}',
      'idempotency_key': localKey, 'reason': reason.trim(),
      'actor_user_id': null, 'created_at_utc_ms': created,
    });
  }

  Future<void> _applyRecipe(
    Transaction txn,
    String entityId,
    String source,
    Map<String, dynamic> data,
  ) async {
    final sku = data['sku'];
    final rawComponents = data['components'];
    final updated = data['updated_at_utc_ms'];
    if (sku is! String || sku.isEmpty || sku != entityId ||
        sku != sku.toUpperCase() || rawComponents is! List ||
        rawComponents.isEmpty || updated is! int || updated <= 0) {
      throw const FormatException('Master recipe definition is invalid.');
    }
    final menu = await txn.query('menu_items', columns: ['id'],
      where: 'UPPER(sku) = ?', whereArgs: [sku], limit: 2);
    if (menu.length != 1) {
      throw StateError('Master recipe SKU must match exactly one terminal menu item.');
    }
    final menuId = menu.single['id'] as String;
    final previous = await txn.query('recipe_sync_versions',
      where: 'menu_item_id = ?', whereArgs: [menuId], limit: 1);
    if (previous.isNotEmpty &&
        updated <= (previous.single['updated_at_utc_ms'] as int)) {
      return;
    }
    final components = <Map<String, Object?>>[];
    final seen = <String>{};
    for (final value in rawComponents) {
      if (value is! Map) {
        throw const FormatException('Master recipe component must be an object.');
      }
      final ingredientId = value['ingredient_id'];
      final quantity = value['quantity_per_menu_unit_milli'];
      if (ingredientId is! String || ingredientId.isEmpty ||
          quantity is! int || quantity <= 0 || quantity > 1000000000 ||
          !seen.add(ingredientId)) {
        throw const FormatException('Master recipe contains an invalid or duplicate component.');
      }
      final ingredient = await txn.query('ingredients', columns: ['id'],
        where: 'id = ? AND is_active = 1',
        whereArgs: [ingredientId], limit: 1);
      if (ingredient.isEmpty) {
        throw StateError('Master recipe references an ingredient not yet synchronized.');
      }
      components.add({
        'ingredient_id': ingredientId,
        'quantity_per_menu_unit_milli': quantity,
      });
    }
    await txn.delete('recipe_components',
      where: 'menu_item_id = ?', whereArgs: [menuId]);
    for (final component in components) {
      await txn.insert('recipe_components', {
        'id': _id(), 'menu_item_id': menuId,
        'ingredient_id': component['ingredient_id'],
        'quantity_per_menu_unit_milli': component['quantity_per_menu_unit_milli'],
      });
    }
    await txn.insert('recipe_sync_versions', {
      'menu_item_id': menuId,
      'updated_at_utc_ms': updated,
      'source_device_id': source,
    }, conflictAlgorithm: ConflictAlgorithm.replace);
  }

  static String _id() {
    final random = Random.secure();
    return List.generate(32, (_) => random.nextInt(16).toRadixString(16)).join();
  }
}

class MasterChangeSyncResult {
  const MasterChangeSyncResult({required this.applied, required this.cursor});
  final int applied;
  final int cursor;
}
