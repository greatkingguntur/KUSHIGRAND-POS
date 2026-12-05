import 'dart:convert';
import 'dart:math';

import 'package:sqflite/sqflite.dart';

import 'app_database.dart';
import 'auth_repository.dart';

class MenuModifierGroup {
  const MenuModifierGroup({
    required this.id,
    required this.name,
    required this.type,
    required this.selectionMin,
    required this.selectionMax,
    required this.isActive,
  });

  final String id;
  final String name;
  final String type;
  final int selectionMin;
  final int selectionMax;
  final bool isActive;

  factory MenuModifierGroup.fromMap(Map<String, Object?> row) => MenuModifierGroup(
    id: row['id']! as String,
    name: row['name']! as String,
    type: row['modifier_type']! as String,
    selectionMin: row['selection_min']! as int,
    selectionMax: row['selection_max']! as int,
    isActive: row['is_active']! as int == 1,
  );
}

class MenuModifierOption {
  const MenuModifierOption({
    required this.id,
    required this.groupId,
    required this.name,
    required this.priceDeltaPaise,
    required this.isAvailable,
    required this.sortOrder,
  });

  final String id;
  final String groupId;
  final String name;
  final int priceDeltaPaise;
  final bool isAvailable;
  final int sortOrder;

  factory MenuModifierOption.fromMap(Map<String, Object?> row) => MenuModifierOption(
    id: row['id']! as String,
    groupId: row['group_id']! as String,
    name: row['name']! as String,
    priceDeltaPaise: row['price_delta_paise']! as int,
    isAvailable: row['is_available']! as int == 1,
    sortOrder: row['sort_order']! as int,
  );
}

/// Admin-owned catalogue for sizes, variants and priced add-ons.
///
/// The order repository copies selected option names and prices into immutable
/// order snapshots. Editing this catalogue therefore never rewrites past bills.
class MenuCustomizationRepository {
  MenuCustomizationRepository(this._database);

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
      whereArgs: [actor.user.id, PosPermission.manageMenu.name],
      limit: 1,
    );
    if (grants.isEmpty || grants.single['granted'] != 1) {
      throw const AuthException('Permission denied: manageMenu.');
    }
  }

  Future<void> _enqueueSync(
    Transaction txn, {
    required String entityId,
    required String kind,
    required Map<String, Object?> payload,
    required int now,
  }) async {
    await txn.insert('sync_queue', {
      'id': _id(),
      'entity_type': 'menu_customization',
      'entity_id': entityId,
      'operation': 'upsert',
      'payload_json': jsonEncode({'kind': kind, ...payload}),
      'idempotency_key': 'menu-customization:$kind:$entityId:$now:${_id()}',
      'status': 'pending',
      'attempt_count': 0,
      'created_at_utc_ms': now,
      'updated_at_utc_ms': now,
    }, conflictAlgorithm: ConflictAlgorithm.ignore);
  }

  Future<void> _audit(
    Transaction txn,
    AuthSession actor,
    String action,
    String type,
    String id,
    Map<String, Object?> details,
    int now,
  ) async {
    await txn.insert('audit_logs', {
      'id': _id(),
      'actor_user_id': actor.user.id,
      'action': action,
      'entity_type': type,
      'entity_id': id,
      'details_json': jsonEncode(details),
      'created_at_utc_ms': now,
    });
  }

  Future<void> _authorizeMenuRead(Transaction txn, AuthSession actor) async {
    final users = await txn.query('users', columns: ['role', 'is_active'],
      where: 'id = ?', whereArgs: [actor.user.id], limit: 1);
    if (users.isEmpty || users.single['is_active'] != 1) {
      throw const AuthException('Your account is inactive or no longer exists. Sign in again.');
    }
    if (users.single['role'] == 'owner') return;
    final grants = await txn.query('user_permissions', columns: ['granted'],
      where: 'user_id = ? AND permission IN (?, ?, ?)',
      whereArgs: [actor.user.id, PosPermission.viewOrders.name,
        PosPermission.manageMenu.name, PosPermission.manageInventory.name], limit: 3);
    if (!grants.any((grant) => grant['granted'] == 1)) {
      throw const AuthException('Permission denied: menu catalogue access.');
    }
  }

  Future<List<MenuModifierGroup>> getGroups({required AuthSession actor, String? menuItemId, bool activeOnly = false}) async {
    final db = await _database.database;
    final rows = await db.transaction((txn) async {
      await _authorizeMenuRead(txn, actor);
      return menuItemId == null
        ? await txn.query(
            'menu_modifier_groups',
            where: activeOnly ? 'is_active = 1' : null,
            orderBy: 'name COLLATE NOCASE',
          )
        : await txn.rawQuery('''
            SELECT g.* FROM menu_modifier_groups g
            JOIN menu_item_modifier_groups m ON m.group_id = g.id
            WHERE m.menu_item_id = ${'?'} ${activeOnly ? 'AND g.is_active = 1' : ''}
            ORDER BY m.sort_order, g.name COLLATE NOCASE
          ''', [menuItemId]);
    });
    return rows.map(MenuModifierGroup.fromMap).toList();
  }

  Future<List<MenuModifierOption>> getOptions({required AuthSession actor, required String groupId, bool availableOnly = false}) async {
    final db = await _database.database;
    final rows = await db.transaction((txn) async {
      await _authorizeMenuRead(txn, actor);
      return txn.query(
      'menu_modifier_options',
      where: 'group_id = ?${availableOnly ? ' AND is_available = 1' : ''}',
      whereArgs: [groupId],
      orderBy: 'sort_order, name COLLATE NOCASE',
      );
    });
    return rows.map(MenuModifierOption.fromMap).toList();
  }

  Future<int> getOptionPriceTotal({required AuthSession actor, required List<String> optionIds}) async {
    if (optionIds.isEmpty) return 0;
    if (optionIds.length > 50) throw ArgumentError('At most 50 modifier options may be selected.');
    final unique = optionIds.toSet();
    if (unique.length != optionIds.length) throw ArgumentError('Duplicate modifier options are not allowed.');
    final db = await _database.database;
    final rows = await db.transaction((txn) async {
      await _authorizeMenuRead(txn, actor);
      return txn.rawQuery('''
      SELECT price_delta_paise FROM menu_modifier_options
      WHERE is_available = 1 AND id IN (${List.filled(unique.length, '?').join(',')})
    ''', unique.toList());
    });
    if (rows.length != unique.length) throw StateError('A selected modifier is no longer available.');
    return rows.fold<int>(0, (sum, row) => sum + (row['price_delta_paise'] as int));
  }

  Future<String> saveGroup({
    required AuthSession actor,
    String? id,
    required String name,
    required String type,
    int selectionMin = 0,
    int selectionMax = 1,
    bool isActive = true,
  }) async {
    final clean = name.trim();
    if (clean.isEmpty || clean.length > 80) throw ArgumentError('Group name must be 1–80 characters.');
    if (!['variant', 'addon'].contains(type)) throw ArgumentError('Modifier type must be variant or addon.');
    if (selectionMin < 0 || selectionMax < selectionMin || selectionMax > 50) {
      throw ArgumentError('Selection limits must satisfy 0 ≤ minimum ≤ maximum ≤ 50.');
    }
    if (type == 'variant' && selectionMax != 1) {
      throw ArgumentError('A variant group must allow exactly one selection.');
    }
    final db = await _database.database;
    final groupId = id ?? _id();
    final now = _now();
    await db.transaction((txn) async {
      await _authorize(txn, actor);
      if (id == null) {
        await txn.insert('menu_modifier_groups', {
          'id': groupId, 'name': clean, 'modifier_type': type,
          'selection_min': selectionMin, 'selection_max': selectionMax,
          'is_active': isActive ? 1 : 0,
          'created_at_utc_ms': now, 'updated_at_utc_ms': now,
        });
      } else {
        final changed = await txn.update('menu_modifier_groups', {
          'name': clean, 'modifier_type': type,
          'selection_min': selectionMin, 'selection_max': selectionMax,
          'is_active': isActive ? 1 : 0, 'updated_at_utc_ms': now,
        }, where: 'id = ?', whereArgs: [groupId]);
        if (changed == 0) throw StateError('Modifier group no longer exists.');
      }
      await _audit(txn, actor, id == null ? 'modifier_group_created' : 'modifier_group_updated',
        'menu_modifier_group', groupId, {
          'name': clean, 'type': type, 'selection_min': selectionMin,
          'selection_max': selectionMax, 'is_active': isActive,
        }, now);
      await _enqueueSync(txn, entityId: groupId, kind: 'group', now: now, payload: {
        'id': groupId, 'name': clean, 'modifier_type': type,
        'selection_min': selectionMin, 'selection_max': selectionMax,
        'is_active': isActive ? 1 : 0,
        'created_at_utc_ms': id == null ? now : (await txn.query('menu_modifier_groups',
          columns: ['created_at_utc_ms'], where: 'id = ?', whereArgs: [groupId])).single['created_at_utc_ms'],
        'updated_at_utc_ms': now,
      });
    });
    return groupId;
  }

  Future<String> saveOption({
    required AuthSession actor,
    String? id,
    required String groupId,
    required String name,
    int priceDeltaPaise = 0,
    bool isAvailable = true,
    int sortOrder = 0,
  }) async {
    final clean = name.trim();
    if (clean.isEmpty || clean.length > 80) throw ArgumentError('Option name must be 1–80 characters.');
    if (priceDeltaPaise < 0) throw ArgumentError('Modifier price cannot be negative.');
    final db = await _database.database;
    final optionId = id ?? _id();
    final now = _now();
    await db.transaction((txn) async {
      await _authorize(txn, actor);
      final groups = await txn.query('menu_modifier_groups', columns: ['id'],
        where: 'id = ?', whereArgs: [groupId], limit: 1);
      if (groups.isEmpty) throw StateError('Modifier group no longer exists.');
      if (id == null) {
        await txn.insert('menu_modifier_options', {
          'id': optionId, 'group_id': groupId, 'name': clean,
          'price_delta_paise': priceDeltaPaise, 'is_available': isAvailable ? 1 : 0,
          'sort_order': sortOrder, 'created_at_utc_ms': now, 'updated_at_utc_ms': now,
        });
      } else {
        final changed = await txn.update('menu_modifier_options', {
          'name': clean, 'price_delta_paise': priceDeltaPaise,
          'is_available': isAvailable ? 1 : 0, 'sort_order': sortOrder,
          'updated_at_utc_ms': now,
        }, where: 'id = ? AND group_id = ?', whereArgs: [optionId, groupId]);
        if (changed == 0) throw StateError('Modifier option no longer exists in this group.');
      }
      await _audit(txn, actor, id == null ? 'modifier_option_created' : 'modifier_option_updated',
        'menu_modifier_option', optionId, {
          'group_id': groupId, 'name': clean,
          'price_delta_paise': priceDeltaPaise, 'is_available': isAvailable,
        }, now);
      await _enqueueSync(txn, entityId: optionId, kind: 'option', now: now, payload: {
        'id': optionId, 'group_id': groupId, 'name': clean,
        'price_delta_paise': priceDeltaPaise, 'is_available': isAvailable ? 1 : 0,
        'sort_order': sortOrder,
        'created_at_utc_ms': id == null ? now : (await txn.query('menu_modifier_options',
          columns: ['created_at_utc_ms'], where: 'id = ?', whereArgs: [optionId])).single['created_at_utc_ms'],
        'updated_at_utc_ms': now,
      });
    });
    return optionId;
  }

  Future<void> assignGroup({
    required AuthSession actor,
    required String menuItemId,
    required String groupId,
    required bool assigned,
    int sortOrder = 0,
  }) async {
    final db = await _database.database;
    final now = _now();
    await db.transaction((txn) async {
      await _authorize(txn, actor);
      final menu = await txn.query('menu_items', columns: ['id', 'sku'],
        where: 'id = ?', whereArgs: [menuItemId], limit: 1);
      final group = await txn.query('menu_modifier_groups', columns: ['id'],
        where: 'id = ? AND is_active = 1', whereArgs: [groupId], limit: 1);
      if (menu.isEmpty || (assigned && group.isEmpty)) {
        throw StateError('Menu item or active modifier group no longer exists.');
      }
      if (assigned) {
        final limits = (await txn.query('menu_modifier_groups',
          columns: ['selection_min'], where: 'id = ?', whereArgs: [groupId], limit: 1)).single;
        final availableOptions = await txn.query('menu_modifier_options', columns: ['id'],
          where: 'group_id = ? AND is_available = 1', whereArgs: [groupId]);
        if (availableOptions.length < (limits['selection_min'] as int)) {
          throw StateError('Add enough available options before assigning this required group.');
        }
        await txn.insert('menu_item_modifier_groups', {
          'menu_item_id': menuItemId, 'group_id': groupId, 'sort_order': sortOrder,
        }, conflictAlgorithm: ConflictAlgorithm.replace);
      } else {
        await txn.delete('menu_item_modifier_groups',
          where: 'menu_item_id = ? AND group_id = ?', whereArgs: [menuItemId, groupId]);
      }
      await _audit(txn, actor, assigned ? 'modifier_group_assigned' : 'modifier_group_unassigned',
        'menu_item', menuItemId, {'group_id': groupId, 'assigned': assigned}, now);
      final sku = (menu.single['sku'] as String?)?.trim();
      if (sku == null || sku.isEmpty) {
        throw StateError('A shared SKU is required before modifier groups can synchronize to other devices.');
      }
      await _enqueueSync(txn, entityId: '$sku:$groupId', kind: 'assignment', now: now, payload: {
        'sku': sku, 'group_id': groupId, 'assigned': assigned, 'sort_order': sortOrder,
      });
    });
  }

  Future<void> setOptionAvailability({
    required AuthSession actor,
    required String optionId,
    required bool available,
  }) async {
    final db = await _database.database;
    final now = _now();
    await db.transaction((txn) async {
      await _authorize(txn, actor);
      final rows = await txn.query('menu_modifier_options',
        columns: ['group_id'], where: 'id = ?', whereArgs: [optionId], limit: 1);
      if (rows.isEmpty) throw StateError('Modifier option no longer exists.');
      final groupId = rows.single['group_id'] as String;
      final group = (await txn.query('menu_modifier_groups',
        columns: ['selection_min'], where: 'id = ?', whereArgs: [groupId], limit: 1)).single;
      if (!available && (group['selection_min'] as int) > 0) {
        final availableRows = await txn.query('menu_modifier_options', columns: ['id'],
          where: 'group_id = ? AND is_available = 1 AND id != ?', whereArgs: [groupId, optionId]);
        if (availableRows.length < (group['selection_min'] as int)) {
          throw StateError('Cannot disable this option: the required group would have too few available choices.');
        }
      }
      await txn.update('menu_modifier_options', {
        'is_available': available ? 1 : 0, 'updated_at_utc_ms': now,
      }, where: 'id = ?', whereArgs: [optionId]);
      await _audit(txn, actor, available ? 'modifier_option_enabled' : 'modifier_option_disabled',
        'menu_modifier_option', optionId, {'is_available': available}, now);
      final option = (await txn.query('menu_modifier_options',
        where: 'id = ?', whereArgs: [optionId], limit: 1)).single;
      await _enqueueSync(txn, entityId: optionId, kind: 'option', now: now, payload: {
        ...option, 'updated_at_utc_ms': now,
      });
    });
  }
}
