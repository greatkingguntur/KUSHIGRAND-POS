import 'dart:convert';
import 'dart:math';

import 'app_database.dart';
import 'auth_repository.dart';

class MenuCategory {
  const MenuCategory({
    required this.id,
    required this.name,
    required this.sortOrder,
    required this.isActive,
  });

  final String id;
  final String name;
  final int sortOrder;
  final bool isActive;

  factory MenuCategory.fromMap(Map<String, Object?> map) => MenuCategory(
        id: map['id']! as String,
        name: map['name']! as String,
        sortOrder: map['sort_order']! as int,
        isActive: (map['is_active']! as int) == 1,
      );
  Future<void> _requirePermission(dynamic txn, AuthSession actor, PosPermission permission) async {
    final users = await txn.query('users', columns: ['role'], where: 'id = ? AND is_active = 1', whereArgs: [actor.user.id], limit: 1);
    if (users.isEmpty) throw const AuthException('Your account is inactive. Sign in again.');
    if (users.single['role'] == 'owner') return;
    final grants = await txn.query('user_permissions', columns: ['permission'], where: 'user_id = ? AND permission = ? AND granted = 1', whereArgs: [actor.user.id, permission.name], limit: 1);
    if (grants.isEmpty) throw AuthException('Permission required: ${permission.name}.');
  }

  Future<void> _audit(dynamic txn, AuthSession actor, String action, String entityType, String entityId, Map<String,Object?> details) async {
    await txn.insert('audit_logs', {
      'id': _newId(), 'actor_user_id': actor.user.id, 'action': action,
      'entity_type': entityType, 'entity_id': entityId,
      'details_json': jsonEncode(details), 'created_at_utc_ms': _now(),
    });
  }

}

class MenuItem {
  const MenuItem({
    required this.id,
    required this.categoryId,
    required this.name,
    required this.description,
    required this.pricePaise,
    required this.taxRateBasisPoints,
    required this.isVegetarian,
    required this.isAvailable,
    required this.sortOrder,
    this.sourcePage,
    this.needsReview = false,
  });

  final String id;
  final String? categoryId;
  final String name;
  final String? description;
  final int pricePaise;
  final int taxRateBasisPoints;
  final bool isVegetarian;
  final bool isAvailable;
  final int sortOrder;
  final int? sourcePage;
  final bool needsReview;

  factory MenuItem.fromMap(Map<String, Object?> map) => MenuItem(
        id: map['id']! as String,
        categoryId: map['category_id'] as String?,
        name: map['name']! as String,
        description: map['description'] as String?,
        pricePaise: map['price_paise']! as int,
        taxRateBasisPoints: map['tax_rate_basis_points']! as int,
        isVegetarian: (map['is_vegetarian']! as int) == 1,
        isAvailable: (map['is_available']! as int) == 1,
        sortOrder: map['sort_order']! as int,
        sourcePage: map['source_page'] as int?,
        needsReview: (map['needs_review'] as int? ?? 0) == 1,
      );
}

class MenuRepository {
  MenuRepository(this._database);

  final AppDatabase _database;

  static String _newId() {
    final random = Random.secure();
    final time = DateTime.now().microsecondsSinceEpoch.toRadixString(16);
    final suffix = List.generate(16, (_) => random.nextInt(16).toRadixString(16)).join();
    return '$time$suffix';
  }

  static int _now() => DateTime.now().toUtc().millisecondsSinceEpoch;

  Future<List<MenuCategory>> getCategories({bool activeOnly = false}) async {
    final rows = await (await _database.database).query(
      'categories',
      where: activeOnly ? 'is_active = 1' : null,
      orderBy: 'sort_order ASC, name COLLATE NOCASE ASC',
    );
    return rows.map(MenuCategory.fromMap).toList();
  }

  Future<List<MenuItem>> getMenuItems({
    String? categoryId,
    bool availableOnly = false,
  }) async {
    final clauses = <String>[];
    final args = <Object?>[];
    if (categoryId != null) {
      clauses.add('category_id = ?');
      args.add(categoryId);
    }
    if (availableOnly) clauses.add('is_available = 1');

    final rows = await (await _database.database).query(
      'menu_items',
      where: clauses.isEmpty ? null : clauses.join(' AND '),
      whereArgs: args.isEmpty ? null : args,
      orderBy: 'sort_order ASC, name COLLATE NOCASE ASC',
    );
    return rows.map(MenuItem.fromMap).toList();
  }

  Future<String> saveCategory({
    required AuthSession actor,
    String? id,
    required String name,
    int sortOrder = 0,
    bool isActive = true,
  }) async {
    final cleanName = name.trim();
    if (cleanName.isEmpty) throw ArgumentError('Category name is required.');
    final db = await _database.database;
    final now = _now();
    final categoryId = id ?? _newId();

    final duplicates = await db.query(
      'categories',
      columns: ['id'],
      where: 'name = ? COLLATE NOCASE AND id != ?',
      whereArgs: [cleanName, categoryId],
      limit: 1,
    );
    if (duplicates.isNotEmpty) {
      throw ArgumentError('A category with this name already exists.');
    }

    if (id == null) {
      await db.insert('categories', {
        'id': categoryId,
        'name': cleanName,
        'sort_order': sortOrder,
        'is_active': isActive ? 1 : 0,
        'created_at_utc_ms': now,
        'updated_at_utc_ms': now,
      });
    } else {
      final changed = await db.update(
        'categories',
        {
          'name': cleanName,
          'sort_order': sortOrder,
          'is_active': isActive ? 1 : 0,
          'updated_at_utc_ms': now,
        },
        where: 'id = ?',
        whereArgs: [id],
      );
      if (changed == 0) throw StateError('Category no longer exists.');
    }
    return categoryId;
  }

  Future<void> setCategoryActive(String id, bool active, {required AuthSession actor}) async {
    final changed = await (await _database.database).update(
      'categories',
      {'is_active': active ? 1 : 0, 'updated_at_utc_ms': _now()},
      where: 'id = ?',
      whereArgs: [id],
    );
    if (changed == 0) throw StateError('Category no longer exists.');
  }

  Future<String> saveMenuItem({
    required AuthSession actor,
    String? id,
    String? categoryId,
    required String name,
    String? description,
    required int pricePaise,
    int taxRateBasisPoints = 0,
    bool isVegetarian = false,
    bool isAvailable = true,
    int sortOrder = 0,
  }) async {
    final cleanName = name.trim();
    if (cleanName.isEmpty) throw ArgumentError('Item name is required.');
    if (pricePaise < 0) throw ArgumentError('Price cannot be negative.');
    if (taxRateBasisPoints < 0 || taxRateBasisPoints > 10000) {
      throw ArgumentError('GST rate must be between 0% and 100%.');
    }

    final db = await _database.database;
    if (categoryId != null) {
      final category = await db.query(
        'categories',
        columns: ['id'],
        where: 'id = ? AND is_active = 1',
        whereArgs: [categoryId],
        limit: 1,
      );
      if (category.isEmpty) {
        throw ArgumentError('Choose an active category.');
      }
    }

    final now = _now();
    final itemId = id ?? _newId();
    final values = {
      'category_id': categoryId,
      'name': cleanName,
      'description': description?.trim().isEmpty ?? true ? null : description!.trim(),
      'price_paise': pricePaise,
      'tax_rate_basis_points': taxRateBasisPoints,
      'is_vegetarian': isVegetarian ? 1 : 0,
      'is_available': isAvailable ? 1 : 0,
      'sort_order': sortOrder,
      'updated_at_utc_ms': now,
    };

    if (id == null) {
      await db.insert('menu_items', {
        'id': itemId,
        ...values,
        'created_at_utc_ms': now,
      });
    } else {
      final changed = await db.update(
        'menu_items',
        values,
        where: 'id = ?',
        whereArgs: [id],
      );
      if (changed == 0) throw StateError('Menu item no longer exists.');
    }
    return itemId;
  }

  Future<void> deleteMenuItem(String id, {required AuthSession actor}) async {
    await (await _database.database).delete(
      'menu_items',
      where: 'id = ?',
      whereArgs: [id],
    );
  }

  Future<void> setMenuItemAvailable(String id, bool available, {required AuthSession actor}) async {
    final changed = await (await _database.database).update(
      'menu_items',
      {
        'is_available': available ? 1 : 0,
        'updated_at_utc_ms': _now(),
      },
      where: 'id = ?',
      whereArgs: [id],
    );
    if (changed == 0) throw StateError('Menu item no longer exists.');
  }
}
