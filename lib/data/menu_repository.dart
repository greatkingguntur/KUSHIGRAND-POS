import 'dart:convert';
import 'dart:math';

import 'package:sqflite/sqflite.dart';

import 'app_database.dart';
import 'auth_repository.dart';

class MenuCategory {
  const MenuCategory({required this.id, required this.name, required this.sortOrder, required this.isActive});
  final String id;
  final String name;
  final int sortOrder;
  final bool isActive;
  factory MenuCategory.fromMap(Map<String, Object?> map) => MenuCategory(
    id: map['id']! as String, name: map['name']! as String,
    sortOrder: map['sort_order']! as int, isActive: (map['is_active']! as int) == 1,
  );
}

class MenuItem {
  const MenuItem({required this.id, required this.categoryId, required this.name, required this.description,
    required this.pricePaise, required this.taxRateBasisPoints, required this.isVegetarian,
    required this.isAvailable, required this.sortOrder, this.sku, this.sourcePage, this.needsReview = false});
  final String id;
  final String? categoryId;
  final String name;
  final String? description;
  final int pricePaise;
  final int taxRateBasisPoints;
  final bool isVegetarian;
  final bool isAvailable;
  final int sortOrder;
  final String? sku;
  final int? sourcePage;
  final bool needsReview;
  factory MenuItem.fromMap(Map<String, Object?> map) => MenuItem(
    id: map['id']! as String, categoryId: map['category_id'] as String?,
    name: map['name']! as String, description: map['description'] as String?,
    pricePaise: map['price_paise']! as int, taxRateBasisPoints: map['tax_rate_basis_points']! as int,
    isVegetarian: (map['is_vegetarian']! as int) == 1, isAvailable: (map['is_available']! as int) == 1,
    sortOrder: map['sort_order']! as int, sku: map['sku'] as String?, sourcePage: map['source_page'] as int?,
    needsReview: (map['needs_review'] as int? ?? 0) == 1,
  );
}

/// All menu writes require a signed-in actor. Authorization is re-read from
/// SQLite inside the same transaction as the mutation and audit event.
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

  Future<void> _authorize(Transaction txn, AuthSession actor, PosPermission permission) async {
    final users = await txn.query('users',
      columns: ['role', 'is_active'], where: 'id = ?', whereArgs: [actor.user.id], limit: 1);
    if (users.isEmpty || users.single['is_active'] != 1) {
      throw const AuthException('Your account is inactive or no longer exists. Sign in again.');
    }
    if (users.single['role'] == 'owner') return;
    final grants = await txn.query('user_permissions',
      columns: ['granted'], where: 'user_id = ? AND permission = ?',
      whereArgs: [actor.user.id, permission.name], limit: 1);
    if (grants.isEmpty || grants.single['granted'] != 1) {
      throw AuthException('Permission denied: ${permission.name}.');
    }
  }

  Future<void> _audit(Transaction txn, AuthSession actor, String action, String entityType,
      String entityId, Map<String, Object?> details, int now) async {
    await txn.insert('audit_logs', {
      'id': _newId(), 'actor_user_id': actor.user.id, 'action': action,
      'entity_type': entityType, 'entity_id': entityId,
      'details_json': jsonEncode(details), 'created_at_utc_ms': now,
    });
  }

  Future<List<MenuCategory>> getCategories({bool activeOnly = false}) async {
    final rows = await (await _database.database).query('categories',
      where: activeOnly ? 'is_active = 1' : null, orderBy: 'sort_order ASC, name COLLATE NOCASE ASC');
    return rows.map(MenuCategory.fromMap).toList();
  }

  Future<List<MenuItem>> getMenuItems({String? categoryId, bool availableOnly = false}) async {
    final clauses = <String>[];
    final args = <Object?>[];
    if (categoryId != null) {
      clauses.add('category_id = ?');
      args.add(categoryId);
    }
    if (availableOnly) {
      clauses.add('is_available = 1 AND needs_review = 0');
    } else {
      clauses.add('needs_review = 0');
    }
    final rows = await (await _database.database).query('menu_items',
      where: clauses.join(' AND '), whereArgs: args.isEmpty ? null : args,
      orderBy: 'sort_order ASC, name COLLATE NOCASE ASC');
    return rows.map(MenuItem.fromMap).toList();
  }

  /// Review queue is intentionally separate from the billable catalogue.
  Future<List<MenuItem>> getItemsNeedingReview() async {
    final rows = await (await _database.database).query('menu_items',
      where: 'needs_review = 1', orderBy: 'sort_order ASC, name COLLATE NOCASE ASC');
    return rows.map(MenuItem.fromMap).toList();
  }

  Future<String> saveCategory({required AuthSession actor, String? id, required String name,
      int sortOrder = 0, bool isActive = true}) async {
    final cleanName = name.trim();
    if (cleanName.isEmpty) throw ArgumentError('Category name is required.');
    final db = await _database.database;
    final categoryId = id ?? _newId();
    final now = _now();
    await db.transaction((txn) async {
      await _authorize(txn, actor, PosPermission.manageMenu);
      final duplicates = await txn.query('categories', columns: ['id'],
        where: 'name = ? COLLATE NOCASE AND id != ?', whereArgs: [cleanName, categoryId], limit: 1);
      if (duplicates.isNotEmpty) throw ArgumentError('A category with this name already exists.');
      if (id == null) {
        await txn.insert('categories', {'id': categoryId, 'name': cleanName, 'sort_order': sortOrder,
          'is_active': isActive ? 1 : 0, 'created_at_utc_ms': now, 'updated_at_utc_ms': now});
      } else {
        final changed = await txn.update('categories', {'name': cleanName, 'sort_order': sortOrder,
          'is_active': isActive ? 1 : 0, 'updated_at_utc_ms': now}, where: 'id = ?', whereArgs: [id]);
        if (changed == 0) throw StateError('Category no longer exists.');
      }
      await _audit(txn, actor, id == null ? 'category_created' : 'category_updated',
        'category', categoryId, {'name': cleanName, 'sort_order': sortOrder, 'is_active': isActive}, now);
    });
    return categoryId;
  }

  Future<void> setCategoryActive(AuthSession actor, String id, bool active) async {
    final db = await _database.database;
    final now = _now();
    await db.transaction((txn) async {
      await _authorize(txn, actor, PosPermission.manageMenu);
      final changed = await txn.update('categories',
        {'is_active': active ? 1 : 0, 'updated_at_utc_ms': now}, where: 'id = ?', whereArgs: [id]);
      if (changed == 0) throw StateError('Category no longer exists.');
      await _audit(txn, actor, active ? 'category_activated' : 'category_deactivated',
        'category', id, {'is_active': active}, now);
    });
  }

  Future<String> saveMenuItem({required AuthSession actor, String? id, String? categoryId,
      required String name, String? description, String? sku, required int pricePaise,
      int taxRateBasisPoints = 0, bool isVegetarian = false,
      bool isAvailable = true, int sortOrder = 0}) async {
    final cleanName = name.trim();
    final cleanSku = sku?.trim().toUpperCase();
    if (cleanName.isEmpty) throw ArgumentError('Item name is required.');
    if (cleanSku != null && cleanSku.isEmpty) throw ArgumentError('SKU cannot be blank.');
    if (cleanSku != null && !RegExp(r'^[A-Z0-9][A-Z0-9._-]{0,63} throw ArgumentError('Price cannot be negative.');
    if (taxRateBasisPoints < 0 || taxRateBasisPoints > 10000) {
      throw ArgumentError('GST rate must be between 0% and 100%.');
    }
    final db = await _database.database;
    final itemId = id ?? _newId();
    final now = _now();
    await db.transaction((txn) async {
      await _authorize(txn, actor, PosPermission.manageMenu);
      final existing = id == null ? <Map<String, Object?>>[] :
        await txn.query('menu_items', where: 'id = ?', whereArgs: [id], limit: 1);
      if (id != null && existing.isEmpty) throw StateError('Menu item no longer exists.');
      final priceChanged = id == null ||
        existing.single['price_paise'] != pricePaise ||
        existing.single['tax_rate_basis_points'] != taxRateBasisPoints;
      if (priceChanged) await _authorize(txn, actor, PosPermission.managePricesAndTax);
      if (cleanSku != null) {
        final duplicateSku = await txn.query('menu_items', columns: ['id'],
          where: 'UPPER(sku) = ? AND id != ?', whereArgs: [cleanSku, itemId], limit: 1);
        if (duplicateSku.isNotEmpty) throw ArgumentError('This SKU is already assigned to another menu item.');
      }
      if (categoryId != null) {
        final category = await txn.query('categories', columns: ['id'],
          where: 'id = ? AND is_active = 1', whereArgs: [categoryId], limit: 1);
        if (category.isEmpty) throw ArgumentError('Choose an active category.');
      }
      final values = {'category_id': categoryId, 'name': cleanName,
        'description': description?.trim().isEmpty ?? true ? null : description!.trim(),
        'sku': cleanSku, 'price_paise': pricePaise, 'tax_rate_basis_points': taxRateBasisPoints,
        'is_vegetarian': isVegetarian ? 1 : 0, 'is_available': isAvailable ? 1 : 0,
        'sort_order': sortOrder, 'updated_at_utc_ms': now};
      if (id == null) {
        await txn.insert('menu_items', {'id': itemId, ...values, 'created_at_utc_ms': now});
      } else {
        await txn.update('menu_items', values, where: 'id = ?', whereArgs: [id]);
      }
      await _audit(txn, actor, id == null ? 'menu_item_created' : 'menu_item_updated',
        'menu_item', itemId, {'name': cleanName, 'sku': cleanSku, 'price_paise': pricePaise,
          'tax_rate_basis_points': taxRateBasisPoints, 'price_or_tax_changed': priceChanged}, now);
    });
    return itemId;
  }

  Future<void> deleteMenuItem(AuthSession actor, String id) async {
    final db = await _database.database;
    final now = _now();
    await db.transaction((txn) async {
      await _authorize(txn, actor, PosPermission.manageMenu);
      await _authorize(txn, actor, PosPermission.deleteMenuItems);
      final rows = await txn.query('menu_items', columns: ['name'],
        where: 'id = ?', whereArgs: [id], limit: 1);
      if (rows.isEmpty) throw StateError('Menu item no longer exists.');
      await txn.delete('menu_items', where: 'id = ?', whereArgs: [id]);
      await _audit(txn, actor, 'menu_item_deleted', 'menu_item', id,
        {'name': rows.single['name']}, now);
    });
  }

  Future<void> setMenuItemAvailable(AuthSession actor, String id, bool available) async {
    final db = await _database.database;
    final now = _now();
    await db.transaction((txn) async {
      await _authorize(txn, actor, PosPermission.manageMenu);
      final changed = await txn.update('menu_items',
        {'is_available': available ? 1 : 0, 'updated_at_utc_ms': now},
        where: 'id = ?', whereArgs: [id]);
      if (changed == 0) throw StateError('Menu item no longer exists.');
      await _audit(txn, actor, available ? 'menu_item_enabled' : 'menu_item_disabled',
        'menu_item', id, {'is_available': available}, now);
    });
  }

  Future<void> approveMenuItem({required AuthSession actor, required String id,
      required int pricePaise, required int taxRateBasisPoints}) async {
    if (pricePaise < 0 || taxRateBasisPoints < 0 || taxRateBasisPoints > 10000) {
      throw ArgumentError('Enter a valid price and GST rate.');
    }
    final db = await _database.database;
    final now = _now();
    await db.transaction((txn) async {
      await _authorize(txn, actor, PosPermission.approveMenuItems);
      await _authorize(txn, actor, PosPermission.managePricesAndTax);
      final changed = await txn.update('menu_items', {
        'price_paise': pricePaise, 'tax_rate_basis_points': taxRateBasisPoints,
        'needs_review': 0, 'updated_at_utc_ms': now,
      }, where: 'id = ? AND needs_review = 1', whereArgs: [id]);
      if (changed == 0) throw StateError('Item is not awaiting review.');
      await _audit(txn, actor, 'menu_item_approved', 'menu_item', id,
        {'price_paise': pricePaise, 'tax_rate_basis_points': taxRateBasisPoints}, now);
    });
  }
}
).hasMatch(cleanSku)) {
      throw ArgumentError('SKU must be 1–64 characters using letters, numbers, dot, underscore or hyphen.');
    }
    if (pricePaise < 0) throw ArgumentError('Price cannot be negative.');
    if (taxRateBasisPoints < 0 || taxRateBasisPoints > 10000) {
      throw ArgumentError('GST rate must be between 0% and 100%.');
    }
    final db = await _database.database;
    final itemId = id ?? _newId();
    final now = _now();
    await db.transaction((txn) async {
      await _authorize(txn, actor, PosPermission.manageMenu);
      final existing = id == null ? <Map<String, Object?>>[] :
        await txn.query('menu_items', where: 'id = ?', whereArgs: [id], limit: 1);
      if (id != null && existing.isEmpty) throw StateError('Menu item no longer exists.');
      final priceChanged = id == null ||
        existing.single['price_paise'] != pricePaise ||
        existing.single['tax_rate_basis_points'] != taxRateBasisPoints;
      if (priceChanged) await _authorize(txn, actor, PosPermission.managePricesAndTax);
      if (categoryId != null) {
        final category = await txn.query('categories', columns: ['id'],
          where: 'id = ? AND is_active = 1', whereArgs: [categoryId], limit: 1);
        if (category.isEmpty) throw ArgumentError('Choose an active category.');
      }
      final values = {'category_id': categoryId, 'name': cleanName,
        'description': description?.trim().isEmpty ?? true ? null : description!.trim(),
        'price_paise': pricePaise, 'tax_rate_basis_points': taxRateBasisPoints,
        'is_vegetarian': isVegetarian ? 1 : 0, 'is_available': isAvailable ? 1 : 0,
        'sort_order': sortOrder, 'updated_at_utc_ms': now};
      if (id == null) {
        await txn.insert('menu_items', {'id': itemId, ...values, 'created_at_utc_ms': now});
      } else {
        await txn.update('menu_items', values, where: 'id = ?', whereArgs: [id]);
      }
      await _audit(txn, actor, id == null ? 'menu_item_created' : 'menu_item_updated',
        'menu_item', itemId, {'name': cleanName, 'price_paise': pricePaise,
          'tax_rate_basis_points': taxRateBasisPoints, 'price_or_tax_changed': priceChanged}, now);
    });
    return itemId;
  }

  Future<void> deleteMenuItem(AuthSession actor, String id) async {
    final db = await _database.database;
    final now = _now();
    await db.transaction((txn) async {
      await _authorize(txn, actor, PosPermission.manageMenu);
      await _authorize(txn, actor, PosPermission.deleteMenuItems);
      final rows = await txn.query('menu_items', columns: ['name'],
        where: 'id = ?', whereArgs: [id], limit: 1);
      if (rows.isEmpty) throw StateError('Menu item no longer exists.');
      await txn.delete('menu_items', where: 'id = ?', whereArgs: [id]);
      await _audit(txn, actor, 'menu_item_deleted', 'menu_item', id,
        {'name': rows.single['name']}, now);
    });
  }

  Future<void> setMenuItemAvailable(AuthSession actor, String id, bool available) async {
    final db = await _database.database;
    final now = _now();
    await db.transaction((txn) async {
      await _authorize(txn, actor, PosPermission.manageMenu);
      final changed = await txn.update('menu_items',
        {'is_available': available ? 1 : 0, 'updated_at_utc_ms': now},
        where: 'id = ?', whereArgs: [id]);
      if (changed == 0) throw StateError('Menu item no longer exists.');
      await _audit(txn, actor, available ? 'menu_item_enabled' : 'menu_item_disabled',
        'menu_item', id, {'is_available': available}, now);
    });
  }

  Future<void> approveMenuItem({required AuthSession actor, required String id,
      required int pricePaise, required int taxRateBasisPoints}) async {
    if (pricePaise < 0 || taxRateBasisPoints < 0 || taxRateBasisPoints > 10000) {
      throw ArgumentError('Enter a valid price and GST rate.');
    }
    final db = await _database.database;
    final now = _now();
    await db.transaction((txn) async {
      await _authorize(txn, actor, PosPermission.approveMenuItems);
      await _authorize(txn, actor, PosPermission.managePricesAndTax);
      final changed = await txn.update('menu_items', {
        'price_paise': pricePaise, 'tax_rate_basis_points': taxRateBasisPoints,
        'needs_review': 0, 'updated_at_utc_ms': now,
      }, where: 'id = ? AND needs_review = 1', whereArgs: [id]);
      if (changed == 0) throw StateError('Item is not awaiting review.');
      await _audit(txn, actor, 'menu_item_approved', 'menu_item', id,
        {'price_paise': pricePaise, 'tax_rate_basis_points': taxRateBasisPoints}, now);
    });
  }
}
).hasMatch(cleanSku)) {
      throw ArgumentError('SKU must be 1–64 characters using letters, numbers, dot, underscore or hyphen.');
    }
    if (pricePaise < 0) throw ArgumentError('Price cannot be negative.');
    if (taxRateBasisPoints < 0 || taxRateBasisPoints > 10000) {
      throw ArgumentError('GST rate must be between 0% and 100%.');
    }
    final db = await _database.database;
    final itemId = id ?? _newId();
    final now = _now();
    await db.transaction((txn) async {
      await _authorize(txn, actor, PosPermission.manageMenu);
      final existing = id == null ? <Map<String, Object?>>[] :
        await txn.query('menu_items', where: 'id = ?', whereArgs: [id], limit: 1);
      if (id != null && existing.isEmpty) throw StateError('Menu item no longer exists.');
      final priceChanged = id == null ||
        existing.single['price_paise'] != pricePaise ||
        existing.single['tax_rate_basis_points'] != taxRateBasisPoints;
      if (priceChanged) await _authorize(txn, actor, PosPermission.managePricesAndTax);
      if (cleanSku != null) {
        final duplicateSku = await txn.query('menu_items', columns: ['id'],
          where: 'UPPER(sku) = ? AND id != ?', whereArgs: [cleanSku, itemId], limit: 1);
        if (duplicateSku.isNotEmpty) throw ArgumentError('This SKU is already assigned to another menu item.');
      }
      if (categoryId != null) {
        final category = await txn.query('categories', columns: ['id'],
          where: 'id = ? AND is_active = 1', whereArgs: [categoryId], limit: 1);
        if (category.isEmpty) throw ArgumentError('Choose an active category.');
      }
      final values = {'category_id': categoryId, 'name': cleanName,
        'description': description?.trim().isEmpty ?? true ? null : description!.trim(),
        'sku': cleanSku, 'price_paise': pricePaise, 'tax_rate_basis_points': taxRateBasisPoints,
        'is_vegetarian': isVegetarian ? 1 : 0, 'is_available': isAvailable ? 1 : 0,
        'sort_order': sortOrder, 'updated_at_utc_ms': now};
      if (id == null) {
        await txn.insert('menu_items', {'id': itemId, ...values, 'created_at_utc_ms': now});
      } else {
        await txn.update('menu_items', values, where: 'id = ?', whereArgs: [id]);
      }
      await _audit(txn, actor, id == null ? 'menu_item_created' : 'menu_item_updated',
        'menu_item', itemId, {'name': cleanName, 'sku': cleanSku, 'price_paise': pricePaise,
          'tax_rate_basis_points': taxRateBasisPoints, 'price_or_tax_changed': priceChanged}, now);
    });
    return itemId;
  }

  Future<void> deleteMenuItem(AuthSession actor, String id) async {
    final db = await _database.database;
    final now = _now();
    await db.transaction((txn) async {
      await _authorize(txn, actor, PosPermission.manageMenu);
      await _authorize(txn, actor, PosPermission.deleteMenuItems);
      final rows = await txn.query('menu_items', columns: ['name'],
        where: 'id = ?', whereArgs: [id], limit: 1);
      if (rows.isEmpty) throw StateError('Menu item no longer exists.');
      await txn.delete('menu_items', where: 'id = ?', whereArgs: [id]);
      await _audit(txn, actor, 'menu_item_deleted', 'menu_item', id,
        {'name': rows.single['name']}, now);
    });
  }

  Future<void> setMenuItemAvailable(AuthSession actor, String id, bool available) async {
    final db = await _database.database;
    final now = _now();
    await db.transaction((txn) async {
      await _authorize(txn, actor, PosPermission.manageMenu);
      final changed = await txn.update('menu_items',
        {'is_available': available ? 1 : 0, 'updated_at_utc_ms': now},
        where: 'id = ?', whereArgs: [id]);
      if (changed == 0) throw StateError('Menu item no longer exists.');
      await _audit(txn, actor, available ? 'menu_item_enabled' : 'menu_item_disabled',
        'menu_item', id, {'is_available': available}, now);
    });
  }

  Future<void> approveMenuItem({required AuthSession actor, required String id,
      required int pricePaise, required int taxRateBasisPoints}) async {
    if (pricePaise < 0 || taxRateBasisPoints < 0 || taxRateBasisPoints > 10000) {
      throw ArgumentError('Enter a valid price and GST rate.');
    }
    final db = await _database.database;
    final now = _now();
    await db.transaction((txn) async {
      await _authorize(txn, actor, PosPermission.approveMenuItems);
      await _authorize(txn, actor, PosPermission.managePricesAndTax);
      final changed = await txn.update('menu_items', {
        'price_paise': pricePaise, 'tax_rate_basis_points': taxRateBasisPoints,
        'needs_review': 0, 'updated_at_utc_ms': now,
      }, where: 'id = ? AND needs_review = 1', whereArgs: [id]);
      if (changed == 0) throw StateError('Item is not awaiting review.');
      await _audit(txn, actor, 'menu_item_approved', 'menu_item', id,
        {'price_paise': pricePaise, 'tax_rate_basis_points': taxRateBasisPoints}, now);
    });
  }
}
).hasMatch(cleanSku)) {
      throw ArgumentError('SKU must be 1–64 characters using letters, numbers, dot, underscore or hyphen.');
    }
    if (pricePaise < 0) throw ArgumentError('Price cannot be negative.');
    if (taxRateBasisPoints < 0 || taxRateBasisPoints > 10000) {
      throw ArgumentError('GST rate must be between 0% and 100%.');
    }
    final db = await _database.database;
    final itemId = id ?? _newId();
    final now = _now();
    await db.transaction((txn) async {
      await _authorize(txn, actor, PosPermission.manageMenu);
      final existing = id == null ? <Map<String, Object?>>[] :
        await txn.query('menu_items', where: 'id = ?', whereArgs: [id], limit: 1);
      if (id != null && existing.isEmpty) throw StateError('Menu item no longer exists.');
      final priceChanged = id == null ||
        existing.single['price_paise'] != pricePaise ||
        existing.single['tax_rate_basis_points'] != taxRateBasisPoints;
      if (priceChanged) await _authorize(txn, actor, PosPermission.managePricesAndTax);
      if (categoryId != null) {
        final category = await txn.query('categories', columns: ['id'],
          where: 'id = ? AND is_active = 1', whereArgs: [categoryId], limit: 1);
        if (category.isEmpty) throw ArgumentError('Choose an active category.');
      }
      final values = {'category_id': categoryId, 'name': cleanName,
        'description': description?.trim().isEmpty ?? true ? null : description!.trim(),
        'price_paise': pricePaise, 'tax_rate_basis_points': taxRateBasisPoints,
        'is_vegetarian': isVegetarian ? 1 : 0, 'is_available': isAvailable ? 1 : 0,
        'sort_order': sortOrder, 'updated_at_utc_ms': now};
      if (id == null) {
        await txn.insert('menu_items', {'id': itemId, ...values, 'created_at_utc_ms': now});
      } else {
        await txn.update('menu_items', values, where: 'id = ?', whereArgs: [id]);
      }
      await _audit(txn, actor, id == null ? 'menu_item_created' : 'menu_item_updated',
        'menu_item', itemId, {'name': cleanName, 'price_paise': pricePaise,
          'tax_rate_basis_points': taxRateBasisPoints, 'price_or_tax_changed': priceChanged}, now);
    });
    return itemId;
  }

  Future<void> deleteMenuItem(AuthSession actor, String id) async {
    final db = await _database.database;
    final now = _now();
    await db.transaction((txn) async {
      await _authorize(txn, actor, PosPermission.manageMenu);
      await _authorize(txn, actor, PosPermission.deleteMenuItems);
      final rows = await txn.query('menu_items', columns: ['name'],
        where: 'id = ?', whereArgs: [id], limit: 1);
      if (rows.isEmpty) throw StateError('Menu item no longer exists.');
      await txn.delete('menu_items', where: 'id = ?', whereArgs: [id]);
      await _audit(txn, actor, 'menu_item_deleted', 'menu_item', id,
        {'name': rows.single['name']}, now);
    });
  }

  Future<void> setMenuItemAvailable(AuthSession actor, String id, bool available) async {
    final db = await _database.database;
    final now = _now();
    await db.transaction((txn) async {
      await _authorize(txn, actor, PosPermission.manageMenu);
      final changed = await txn.update('menu_items',
        {'is_available': available ? 1 : 0, 'updated_at_utc_ms': now},
        where: 'id = ?', whereArgs: [id]);
      if (changed == 0) throw StateError('Menu item no longer exists.');
      await _audit(txn, actor, available ? 'menu_item_enabled' : 'menu_item_disabled',
        'menu_item', id, {'is_available': available}, now);
    });
  }

  Future<void> approveMenuItem({required AuthSession actor, required String id,
      required int pricePaise, required int taxRateBasisPoints}) async {
    if (pricePaise < 0 || taxRateBasisPoints < 0 || taxRateBasisPoints > 10000) {
      throw ArgumentError('Enter a valid price and GST rate.');
    }
    final db = await _database.database;
    final now = _now();
    await db.transaction((txn) async {
      await _authorize(txn, actor, PosPermission.approveMenuItems);
      await _authorize(txn, actor, PosPermission.managePricesAndTax);
      final changed = await txn.update('menu_items', {
        'price_paise': pricePaise, 'tax_rate_basis_points': taxRateBasisPoints,
        'needs_review': 0, 'updated_at_utc_ms': now,
      }, where: 'id = ? AND needs_review = 1', whereArgs: [id]);
      if (changed == 0) throw StateError('Item is not awaiting review.');
      await _audit(txn, actor, 'menu_item_approved', 'menu_item', id,
        {'price_paise': pricePaise, 'tax_rate_basis_points': taxRateBasisPoints}, now);
    });
  }
}
