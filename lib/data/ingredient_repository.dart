import 'dart:convert';
import 'dart:math';

import 'package:sqflite/sqflite.dart';

import 'app_database.dart';
import 'auth_repository.dart';

class RecipeComponentInput {
  const RecipeComponentInput({
    required this.ingredientId,
    required this.quantityPerMenuUnitMilli,
  });

  final String ingredientId;
  /// Quantity used for one menu unit, stored in thousandths of the ingredient unit.
  final int quantityPerMenuUnitMilli;
}

class IngredientRepository {
  IngredientRepository(this._database);
  final AppDatabase _database;

  static String _id() {
    final random = Random.secure();
    return List.generate(32, (_) => random.nextInt(16).toRadixString(16)).join();
  }

  static int _now() => DateTime.now().toUtc().millisecondsSinceEpoch;

  Future<void> _recordLocalMasterChange(
    Transaction txn, {
    required String entityType,
    required String entityId,
    required String idempotencyKey,
    required Map<String, dynamic> payload,
    required int createdAtUtcMs,
  }) async {
    // Changes made in the master UI must be visible to paired terminals too.
    // The master feed is scoped to the authenticated master server, so this
    // stable source label distinguishes master-local edits from terminal edits.
    await txn.insert('master_change_log', {
      'entity_type': entityType,
      'entity_id': entityId,
      'source_device_id': 'master-local',
      'idempotency_key': idempotencyKey,
      'payload_json': jsonEncode(payload),
      'created_at_utc_ms': createdAtUtcMs,
    }, conflictAlgorithm: ConflictAlgorithm.ignore);
  }

  Future<void> _authorize(Transaction txn, AuthSession actor) async {
    final users = await txn.query('users', columns: ['is_active'],
      where: 'id = ?', whereArgs: [actor.user.id], limit: 1);
    if (users.isEmpty || users.single['is_active'] != 1) {
      throw const AuthException('Your account is inactive or no longer exists. Sign in again.');
    }
    if (!actor.can(PosPermission.manageInventory)) {
      throw const AuthException('You do not have permission to manage ingredient inventory.');
    }
  }

  Future<List<Map<String, Object?>>> getIngredients({bool activeOnly = true}) async {
    final db = await _database.database;
    return db.query('ingredients',
      where: activeOnly ? 'is_active = 1' : null,
      orderBy: 'name COLLATE NOCASE');
  }

  Future<String> saveIngredient({
    required AuthSession actor,
    String? id,
    required String name,
    required String unitCode,
    required int openingStockMilli,
    required int lowStockThresholdMilli,
  }) async {
    final cleanName = name.trim();
    if (cleanName.isEmpty || cleanName.length > 120) {
      throw ArgumentError('Ingredient name is required and must be at most 120 characters.');
    }
    if (!const {'g', 'ml', 'each'}.contains(unitCode)) {
      throw ArgumentError('Choose g, ml or each as the ingredient unit.');
    }
    if (openingStockMilli < 0 || lowStockThresholdMilli < 0) {
      throw ArgumentError('Ingredient quantities cannot be negative.');
    }
    final db = await _database.database;
    final ingredientId = id ?? _id();
    final now = _now();
    await db.transaction((txn) async {
      await _authorize(txn, actor);
      if (id == null) {
        await txn.insert('ingredients', {
          'id': ingredientId, 'name': cleanName, 'unit_code': unitCode,
          'stock_quantity_milli': openingStockMilli,
          'low_stock_threshold_milli': lowStockThresholdMilli,
          'is_active': 1, 'created_at_utc_ms': now, 'updated_at_utc_ms': now,
        });
        await txn.insert('sync_queue', {
          'id': _id(), 'entity_type': 'ingredient', 'entity_id': ingredientId,
          'operation': 'upsert', 'payload_json': jsonEncode({'id': ingredientId,
            'name': cleanName, 'unit_code': unitCode, 'stock_quantity_milli': openingStockMilli,
            'low_stock_threshold_milli': lowStockThresholdMilli, 'is_active': true,
            'created_at_utc_ms': now, 'updated_at_utc_ms': now}),
          'idempotency_key': 'ingredient:$ingredientId:$now', 'status': 'pending',
          'attempt_count': 0, 'created_at_utc_ms': now, 'updated_at_utc_ms': now,
        });
        await _recordLocalMasterChange(txn,
          entityType: 'ingredient', entityId: ingredientId,
          idempotencyKey: 'ingredient:$ingredientId:$now',
          createdAtUtcMs: now,
          payload: {'id': ingredientId, 'name': cleanName, 'unit_code': unitCode,
            'low_stock_threshold_milli': lowStockThresholdMilli, 'is_active': true,
            'created_at_utc_ms': now, 'updated_at_utc_ms': now});
        if (openingStockMilli > 0) {
          await txn.insert('ingredient_movements', {
            'id': _id(), 'ingredient_id': ingredientId, 'movement_type': 'opening',
            'quantity_delta_milli': openingStockMilli, 'stock_after_milli': openingStockMilli,
            'idempotency_key': 'ingredient-opening:$ingredientId',
            'reason': 'Opening balance', 'actor_user_id': actor.user.id,
            'created_at_utc_ms': now,
          });
          await _recordLocalMasterChange(txn,
            entityType: 'ingredient_movement',
            entityId: 'ingredient-opening:$ingredientId',
            idempotencyKey: 'ingredient-opening:$ingredientId',
            createdAtUtcMs: now,
            payload: {'ingredient_id': ingredientId, 'movement_type': 'opening',
              'quantity_delta_milli': openingStockMilli,
              'idempotency_key': 'ingredient-opening:$ingredientId',
              'reason': 'Opening balance', 'created_at_utc_ms': now});
          await txn.insert('sync_queue', {
            'id': _id(), 'entity_type': 'ingredient_movement',
            'entity_id': 'ingredient-opening:$ingredientId', 'operation': 'upsert',
            'payload_json': jsonEncode({'ingredient_id': ingredientId, 'movement_type': 'opening',
              'quantity_delta_milli': openingStockMilli,
              'idempotency_key': 'ingredient-opening:$ingredientId',
              'reason': 'Opening balance', 'created_at_utc_ms': now}),
            'idempotency_key': 'ingredient-movement:ingredient-opening:$ingredientId',
            'status': 'pending', 'attempt_count': 0, 'created_at_utc_ms': now + 1,
            'updated_at_utc_ms': now,
          });
        }
      } else {
        final existing = await txn.query('ingredients', columns: ['id', 'unit_code'],
          where: 'id = ?', whereArgs: [id], limit: 1);
        if (existing.isEmpty) throw StateError('Ingredient no longer exists.');
        if (existing.single['unit_code'] != unitCode) {
          throw StateError('An ingredient unit cannot be changed after creation.');
        }
        await txn.update('ingredients', {
          'name': cleanName, 'unit_code': unitCode,
          'low_stock_threshold_milli': lowStockThresholdMilli,
          'updated_at_utc_ms': now,
        }, where: 'id = ?', whereArgs: [id]);
        await txn.insert('sync_queue', {
          'id': _id(), 'entity_type': 'ingredient', 'entity_id': ingredientId,
          'operation': 'upsert', 'payload_json': jsonEncode({'id': ingredientId,
            'name': cleanName, 'unit_code': unitCode,
            'low_stock_threshold_milli': lowStockThresholdMilli, 'is_active': true,
            'updated_at_utc_ms': now}),
          'idempotency_key': 'ingredient:$ingredientId:$now', 'status': 'pending',
          'attempt_count': 0, 'created_at_utc_ms': now, 'updated_at_utc_ms': now,
        });
      }
        await _recordLocalMasterChange(txn,
          entityType: 'ingredient', entityId: ingredientId,
          idempotencyKey: 'ingredient:$ingredientId:$now',
          createdAtUtcMs: now,
          payload: {'id': ingredientId, 'name': cleanName, 'unit_code': unitCode,
            'low_stock_threshold_milli': lowStockThresholdMilli, 'is_active': true,
            'updated_at_utc_ms': now});
      }
      await txn.insert('audit_logs', {
        'id': _id(), 'actor_user_id': actor.user.id,
        'action': id == null ? 'ingredient_created' : 'ingredient_updated',
        'entity_type': 'ingredient', 'entity_id': ingredientId,
        'details_json': jsonEncode({'name': cleanName, 'unit_code': unitCode,
          'opening_stock_milli': id == null ? openingStockMilli : null,
          'low_stock_threshold_milli': lowStockThresholdMilli}),
        'created_at_utc_ms': now,
      });
    });
    return ingredientId;
  }

  Future<int> adjustIngredientStock({
    required AuthSession actor,
    required String ingredientId,
    required int quantityDeltaMilli,
    required String reason,
    required String idempotencyKey,
  }) async {
    if (quantityDeltaMilli == 0) throw ArgumentError('Stock adjustment cannot be zero.');
    final cleanReason = reason.trim();
    if (cleanReason.isEmpty || cleanReason.length > 500) {
      throw ArgumentError('Enter a reason of 1–500 characters.');
    }
    final key = idempotencyKey.trim();
    if (key.isEmpty) throw ArgumentError('An idempotency key is required.');
    final db = await _database.database;
    return db.transaction((txn) async {
      await _authorize(txn, actor);
      final prior = await txn.query('ingredient_movements',
        where: 'idempotency_key = ?', whereArgs: [key], limit: 1);
      if (prior.isNotEmpty) {
        final row = prior.single;
        if (row['ingredient_id'] != ingredientId ||
            row['quantity_delta_milli'] != quantityDeltaMilli) {
          throw StateError('This idempotency key was already used for a different ingredient movement.');
        }
        return row['stock_after_milli'] as int;
      }
      final rows = await txn.query('ingredients',
        columns: ['stock_quantity_milli', 'is_active'],
        where: 'id = ?', whereArgs: [ingredientId], limit: 1);
      if (rows.isEmpty || rows.single['is_active'] != 1) {
        throw StateError('Ingredient is missing or inactive.');
      }
      final current = rows.single['stock_quantity_milli'] as int;
      final updated = current + quantityDeltaMilli;
      if (updated < 0) throw StateError('Insufficient ingredient stock.');
      final now = _now();
      await txn.update('ingredients', {
        'stock_quantity_milli': updated, 'updated_at_utc_ms': now,
      }, where: 'id = ?', whereArgs: [ingredientId]);
      await txn.insert('ingredient_movements', {
        'id': _id(), 'ingredient_id': ingredientId,
        'movement_type': quantityDeltaMilli > 0 ? 'restock' : 'adjustment',
        'quantity_delta_milli': quantityDeltaMilli,
        'stock_after_milli': updated, 'idempotency_key': key,
        'reason': cleanReason, 'actor_user_id': actor.user.id,
        'created_at_utc_ms': now,
      });
      await txn.insert('sync_queue', {
        'id': _id(), 'entity_type': 'ingredient_movement', 'entity_id': key,
        'operation': 'upsert', 'payload_json': jsonEncode({'ingredient_id': ingredientId,
          'movement_type': quantityDeltaMilli > 0 ? 'restock' : 'adjustment',
          'quantity_delta_milli': quantityDeltaMilli, 'idempotency_key': key,
          'reason': cleanReason, 'created_at_utc_ms': now}),
        'idempotency_key': 'ingredient-movement:$key', 'status': 'pending',
        'attempt_count': 0, 'created_at_utc_ms': now, 'updated_at_utc_ms': now,
      });
      await _recordLocalMasterChange(txn,
        entityType: 'ingredient_movement', entityId: key,
        idempotencyKey: key, createdAtUtcMs: now,
        payload: {'ingredient_id': ingredientId,
          'movement_type': quantityDeltaMilli > 0 ? 'restock' : 'adjustment',
          'quantity_delta_milli': quantityDeltaMilli, 'idempotency_key': key,
          'reason': cleanReason, 'created_at_utc_ms': now});
      await txn.insert('audit_logs', {
        'id': _id(), 'actor_user_id': actor.user.id,
        'action': quantityDeltaMilli > 0 ? 'ingredient_restocked' : 'ingredient_stock_adjusted',
        'entity_type': 'ingredient', 'entity_id': ingredientId,
        'details_json': jsonEncode({'delta_milli': quantityDeltaMilli,
          'stock_after_milli': updated, 'reason': cleanReason}),
        'created_at_utc_ms': now,
      });
      return updated;
    });
  }

  Future<void> saveRecipe({
    required AuthSession actor,
    required String menuItemId,
    required List<RecipeComponentInput> components,
  }) async {
    if (components.isEmpty) throw ArgumentError('A recipe must contain at least one ingredient.');
    final seen = <String>{};
    for (final component in components) {
      if (component.ingredientId.trim().isEmpty ||
          component.quantityPerMenuUnitMilli <= 0 ||
          component.quantityPerMenuUnitMilli > 1000000000) {
        throw ArgumentError('Each recipe ingredient must have a valid positive quantity.');
      }
      if (!seen.add(component.ingredientId)) {
        throw ArgumentError('An ingredient can appear only once in a recipe.');
      }
    }
    final db = await _database.database;
    final now = _now();
    await db.transaction((txn) async {
      await _authorize(txn, actor);
      final menu = await txn.query('menu_items', columns: ['id', 'sku'],
        where: 'id = ?', whereArgs: [menuItemId], limit: 1);
      if (menu.isEmpty) throw StateError('Menu item not found.');
      final sku = (menu.single['sku'] as String?)?.trim().toUpperCase();
      if (sku == null || sku.isEmpty) {
        throw StateError('A shared menu SKU is required before synchronizing this recipe.');
      }
      for (final component in components) {
        final ingredient = await txn.query('ingredients', columns: ['id'],
          where: 'id = ? AND is_active = 1', whereArgs: [component.ingredientId], limit: 1);
        if (ingredient.isEmpty) throw ArgumentError('A selected ingredient is inactive or no longer exists.');
      }
      await txn.delete('recipe_components', where: 'menu_item_id = ?', whereArgs: [menuItemId]);
      for (final component in components) {
        await txn.insert('recipe_components', {
          'id': _id(), 'menu_item_id': menuItemId,
          'ingredient_id': component.ingredientId,
          'quantity_per_menu_unit_milli': component.quantityPerMenuUnitMilli,
        });
      }
      await txn.insert('sync_queue', {
        'id': _id(), 'entity_type': 'recipe', 'entity_id': sku,
        'operation': 'upsert',
        'payload_json': jsonEncode({
          'sku': sku,
          'components': components.map((component) => {
            'ingredient_id': component.ingredientId,
            'quantity_per_menu_unit_milli': component.quantityPerMenuUnitMilli,
          }).toList(),
          'updated_at_utc_ms': now,
        }),
        'idempotency_key': 'recipe:$sku:$now', 'status': 'pending',
        'attempt_count': 0, 'created_at_utc_ms': now, 'updated_at_utc_ms': now,
      });
      await _recordLocalMasterChange(txn,
        entityType: 'recipe', entityId: sku,
        idempotencyKey: 'recipe:$sku:$now', createdAtUtcMs: now,
        payload: {'sku': sku,
          'components': components.map((component) => {
            'ingredient_id': component.ingredientId,
            'quantity_per_menu_unit_milli': component.quantityPerMenuUnitMilli,
          }).toList(),
          'updated_at_utc_ms': now});
      await txn.insert('audit_logs', {
        'id': _id(), 'actor_user_id': actor.user.id,
        'action': 'recipe_saved', 'entity_type': 'menu_item', 'entity_id': menuItemId,
        'details_json': jsonEncode({'components': components.map((c) => {
          'ingredient_id': c.ingredientId,
          'quantity_per_menu_unit_milli': c.quantityPerMenuUnitMilli,
        }).toList()}),
        'created_at_utc_ms': now,
      });
    });
  }

  Future<List<Map<String, Object?>>> getRecipe(String menuItemId) async {
    final db = await _database.database;
    return db.rawQuery('''
      SELECT rc.ingredient_id, rc.quantity_per_menu_unit_milli,
        i.name, i.unit_code, i.stock_quantity_milli, i.low_stock_threshold_milli
      FROM recipe_components rc
      JOIN ingredients i ON i.id = rc.ingredient_id
      WHERE rc.menu_item_id = ?
      ORDER BY i.name COLLATE NOCASE
    ''', [menuItemId]);
  }

  Future<void> setIngredientActive({
    required AuthSession actor,
    required String ingredientId,
    required bool active,
  }) async {
    final db = await _database.database;
    final now = _now();
    await db.transaction((txn) async {
      await _authorize(txn, actor);
      if (!active) {
        final used = await txn.query('recipe_components', columns: ['id'],
          where: 'ingredient_id = ?', whereArgs: [ingredientId], limit: 1);
        if (used.isNotEmpty) {
          throw StateError('Remove this ingredient from recipes before deactivating it.');
        }
      }
      final rows = await txn.query('ingredients',
        where: 'id = ?', whereArgs: [ingredientId], limit: 1);
      if (rows.isEmpty) throw StateError('Ingredient not found.');
      final ingredient = rows.single;
      if ((ingredient['is_active'] as int) == (active ? 1 : 0)) return;
      await txn.update('ingredients', {
        'is_active': active ? 1 : 0, 'updated_at_utc_ms': now,
      }, where: 'id = ?', whereArgs: [ingredientId]);
      await txn.insert('sync_queue', {
        'id': _id(), 'entity_type': 'ingredient', 'entity_id': ingredientId,
        'operation': 'upsert',
        'payload_json': jsonEncode({
          'id': ingredientId,
          'name': ingredient['name'],
          'unit_code': ingredient['unit_code'],
          'low_stock_threshold_milli': ingredient['low_stock_threshold_milli'],
          'is_active': active,
          'created_at_utc_ms': ingredient['created_at_utc_ms'],
          'updated_at_utc_ms': now,
        }),
        'idempotency_key': 'ingredient:$ingredientId:$now',
        'status': 'pending', 'attempt_count': 0,
        'created_at_utc_ms': now, 'updated_at_utc_ms': now,
      });
      await _recordLocalMasterChange(txn,
        entityType: 'ingredient', entityId: ingredientId,
        idempotencyKey: 'ingredient:$ingredientId:$now', createdAtUtcMs: now,
        payload: {'id': ingredientId, 'name': ingredient['name'],
          'unit_code': ingredient['unit_code'],
          'low_stock_threshold_milli': ingredient['low_stock_threshold_milli'],
          'is_active': active, 'created_at_utc_ms': ingredient['created_at_utc_ms'],
          'updated_at_utc_ms': now});
      await txn.insert('audit_logs', {
        'id': _id(), 'actor_user_id': actor.user.id,
        'action': active ? 'ingredient_activated' : 'ingredient_deactivated',
        'entity_type': 'ingredient', 'entity_id': ingredientId,
        'created_at_utc_ms': now,
      });
    });
  }
}
