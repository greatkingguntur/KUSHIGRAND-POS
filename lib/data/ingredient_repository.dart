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
        if (openingStockMilli > 0) {
          await txn.insert('ingredient_movements', {
            'id': _id(), 'ingredient_id': ingredientId, 'movement_type': 'opening',
            'quantity_delta_milli': openingStockMilli, 'stock_after_milli': openingStockMilli,
            'idempotency_key': 'ingredient-opening:$ingredientId',
            'reason': 'Opening balance', 'actor_user_id': actor.user.id,
            'created_at_utc_ms': now,
          });
        }
      } else {
        final existing = await txn.query('ingredients', columns: ['id'],
          where: 'id = ?', whereArgs: [id], limit: 1);
        if (existing.isEmpty) throw StateError('Ingredient no longer exists.');
        await txn.update('ingredients', {
          'name': cleanName, 'unit_code': unitCode,
          'low_stock_threshold_milli': lowStockThresholdMilli,
          'updated_at_utc_ms': now,
        }, where: 'id = ?', whereArgs: [id]);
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
      final menu = await txn.query('menu_items', columns: ['id'],
        where: 'id = ?', whereArgs: [menuItemId], limit: 1);
      if (menu.isEmpty) throw StateError('Menu item not found.');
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
      final changed = await txn.update('ingredients', {
        'is_active': active ? 1 : 0, 'updated_at_utc_ms': now,
      }, where: 'id = ?', whereArgs: [ingredientId]);
      if (changed == 0) throw StateError('Ingredient not found.');
      await txn.insert('audit_logs', {
        'id': _id(), 'actor_user_id': actor.user.id,
        'action': active ? 'ingredient_activated' : 'ingredient_deactivated',
        'entity_type': 'ingredient', 'entity_id': ingredientId,
        'created_at_utc_ms': now,
      });
    });
  }
}
