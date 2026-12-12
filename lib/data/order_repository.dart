import 'dart:convert';
import 'dart:math';

import 'package:sqflite/sqflite.dart';

import 'app_database.dart';
import 'auth_repository.dart';

class OrderLineInput {
  const OrderLineInput({required this.menuItemId, required this.quantityMilli, this.notes, this.selectedModifierOptionIds = const []});
  final String menuItemId;
  /// 1000 = one item; 1500 = one and a half.
  final int quantityMilli;
  final String? notes;
  final List<String> selectedModifierOptionIds;
}

class CreatedOrder {
  const CreatedOrder({required this.id, required this.orderNumber, required this.totalPaise, required this.reused});
  final String id;
  final String orderNumber;
  final int totalPaise;
  /// True when an earlier request with the same idempotency key was returned.
  final bool reused;
}

class OrderRepository {
  OrderRepository(this._database);
  final AppDatabase _database;

  static String _id() {
    final random = Random.secure();
    return List.generate(32, (_) => random.nextInt(16).toRadixString(16)).join();
  }
  static int _now() => DateTime.now().toUtc().millisecondsSinceEpoch;
  static int _roundDiv(int numerator, int denominator) => (numerator + denominator ~/ 2) ~/ denominator;

  Future<void> _requireActiveActor(Transaction txn, AuthSession actor) async {
    final rows = await txn.query('users', columns: ['is_active'], where: 'id = ?', whereArgs: [actor.user.id], limit: 1);
    if (rows.isEmpty || rows.single['is_active'] != 1) {
      throw const AuthException('Your account is inactive or no longer exists. Sign in again.');
    }
  }

  Future<void> _requireKitchenReadAccess(Transaction txn, AuthSession actor) async {
    await _requireActiveActor(txn, actor);
    if (!actor.isOwner && !actor.can(PosPermission.viewOrders)) {
      throw const AuthException('You do not have permission to view kitchen tickets.');
    }
  }

  Future<String> _localDeviceId(Transaction txn) async {
    final devices = await txn.query('devices', columns: ['id'], where: 'is_active = 1', limit: 1);
    if (devices.isNotEmpty) return devices.single['id'] as String;
    final id = _id();
    await txn.insert('devices', {
      'id': id,
      'device_name': 'This device',
      'device_role': 'master',
      'is_active': 1,
      'last_seen_utc_ms': _now(),
      'created_at_utc_ms': _now(),
    });
    return id;
  }

  /// Persists the exact order/payment request before checkout starts. The single
  /// active slot is intentionally retained after errors or app restarts so retries
  /// reuse both idempotency keys and cannot create duplicate orders/payments.
  Future<void> saveCheckoutAttempt(Map<String, Object?> payload) async {
    final db = await _database.database;
    final now = _now();
    await db.insert('checkout_attempts', {
      'id': 'active',
      'payload_json': jsonEncode(payload),
      'created_at_utc_ms': now,
      'updated_at_utc_ms': now,
    }, conflictAlgorithm: ConflictAlgorithm.replace);
  }

  Future<Map<String, Object?>?> getCheckoutAttempt() async {
    final db = await _database.database;
    final rows = await db.query('checkout_attempts', where: 'id = ?', whereArgs: ['active'], limit: 1);
    if (rows.isEmpty) return null;
    final decoded = jsonDecode(rows.single['payload_json'] as String);
    if (decoded is! Map<String, dynamic>) {
      throw const FormatException('Saved checkout attempt is invalid.');
    }
    return Map<String, Object?>.from(decoded);
  }

  Future<void> completeCheckoutAttempt() async {
    final db = await _database.database;
    await db.delete('checkout_attempts', where: 'id = ?', whereArgs: ['active']);
  }


  Future<void> saveKioskCheckoutAttempt(Map<String, Object?> payload) async {
    final db = await _database.database;
    final now = _now();
    await db.insert('kiosk_checkout_attempts', {
      'id': 'active',
      'payload_json': jsonEncode(payload),
      'created_at_utc_ms': now,
      'updated_at_utc_ms': now,
    }, conflictAlgorithm: ConflictAlgorithm.replace);
  }

  Future<Map<String, Object?>?> getKioskCheckoutAttempt() async {
    final db = await _database.database;
    final rows = await db.query('kiosk_checkout_attempts',
      where: 'id = ?', whereArgs: ['active'], limit: 1);
    if (rows.isEmpty) return null;
    final decoded = jsonDecode(rows.single['payload_json'] as String);
    if (decoded is! Map<String, dynamic>) {
      throw const FormatException('Saved kiosk checkout attempt is invalid.');
    }
    return Map<String, Object?>.from(decoded);
  }

  Future<void> completeKioskCheckoutAttempt() async {
    final db = await _database.database;
    await db.delete('kiosk_checkout_attempts', where: 'id = ?', whereArgs: ['active']);
  }

  Future<void> recordKioskOperationalEvent({
    required AuthSession actor,
    required String eventType,
    Map<String, Object?> details = const {},
  }) async {
    const allowed = {
      'session_started', 'session_cleared', 'session_abandoned',
      'checkout_failed', 'checkout_completed', 'maintenance_enabled',
      'maintenance_disabled', 'kiosk_enabled', 'kiosk_disabled',
    };
    if (!allowed.contains(eventType)) throw ArgumentError('Unsupported kiosk event.');
    final db = await _database.database;
    await db.transaction((txn) async {
      await _requireActiveActor(txn, actor);
      await txn.insert('kiosk_operational_events', {
        'id': _id(),
        'event_type': eventType,
        'details_json': jsonEncode(details),
        'actor_user_id': actor.user.id,
        'created_at_utc_ms': _now(),
      });
      await txn.insert('audit_logs', {
        'id': _id(),
        'actor_user_id': actor.user.id,
        'action': 'kiosk_$eventType',
        'entity_type': 'kiosk',
        'entity_id': 'default',
        'details_json': jsonEncode(details),
        'created_at_utc_ms': _now(),
      });
    });
  }

  Future<Map<String, Object?>> getKioskOperationsSummary({
    required AuthSession actor,
  }) async {
    if (!actor.isOwner) {
      throw const AuthException('Only the restaurant owner can view kiosk operations.');
    }
    final db = await _database.database;
    return db.transaction((txn) async {
      await _requireActiveActor(txn, actor);
      final now = DateTime.now();
      final start = DateTime(now.year, now.month, now.day).toUtc().millisecondsSinceEpoch;
      final rows = await txn.rawQuery('''
        SELECT COUNT(*) AS order_count,
          COALESCE(SUM(total_paise), 0) AS order_sales_paise,
          COALESCE(SUM(CASE WHEN payment_status = 'paid' THEN total_paise ELSE 0 END), 0) AS collected_paise,
          COALESCE(SUM(CASE WHEN status NOT IN ('completed','cancelled') THEN 1 ELSE 0 END), 0) AS active_orders
        FROM orders
        WHERE source_channel = 'kiosk' AND created_at_utc_ms >= ?
      ''', [start]);
      final failures = await txn.rawQuery('''
        SELECT COUNT(*) AS n FROM kiosk_operational_events
        WHERE event_type = 'checkout_failed' AND created_at_utc_ms >= ?
      ''', [start]);
      final abandoned = await txn.rawQuery('''
        SELECT COUNT(*) AS n FROM kiosk_operational_events
        WHERE event_type = 'session_abandoned' AND created_at_utc_ms >= ?
      ''', [start]);
      final settings = await txn.query('kiosk_settings', where: "id = 'default'", limit: 1);
      final enabled = settings.isEmpty || settings.single['is_enabled'] == 1;
      final maintenance = settings.isNotEmpty && settings.single['maintenance_mode'] == 1;
      return {
        ...Map<String, Object?>.from(rows.single),
        'failed_checkouts': failures.single['n'] as int,
        'abandoned_sessions': abandoned.single['n'] as int,
        'enabled': enabled,
        'maintenance_mode': maintenance,
        'active_kiosks': enabled && !maintenance ? 1 : 0,
        'kiosk_status': !enabled ? 'disabled' : maintenance ? 'maintenance' : 'active',
      };
    });
  }

  Future<CreatedOrder> createOrder({
    required AuthSession actor,
    required String idempotencyKey,
    required String orderType,
    required List<OrderLineInput> lines,
    String? tableId,
    String? customerName,
    String? customerPhone,
    String? notes,
    int discountPaise = 0,
    int serviceChargePaise = 0,
    bool kioskOrder = false,
  }) async {
    final key = idempotencyKey.trim();
    if (key.isEmpty) throw ArgumentError('An idempotency key is required.');
    if (!['dine_in', 'takeaway', 'delivery'].contains(orderType)) throw ArgumentError('Invalid order type.');
    if (lines.isEmpty) throw ArgumentError('Add at least one item.');
    if (lines.any((line) => line.quantityMilli <= 0)) throw ArgumentError('Item quantities must be greater than zero.');
    if (discountPaise < 0 || serviceChargePaise < 0) throw ArgumentError('Discount and service charge cannot be negative.');

    final db = await _database.database;
    return db.transaction((txn) async {
      await _requireActiveActor(txn, actor);
      final prior = await txn.query('orders', where: 'idempotency_key = ?', whereArgs: [key], limit: 1);
      if (prior.isNotEmpty) {
        final row = prior.single;
        Object? normalized(Object? value) {
          if (value is! String) return value;
          final trimmed = value.trim();
          return trimmed.isEmpty ? null : trimmed;
        }

        final existingItems = await txn.query(
          'order_items',
          where: 'order_id = ?',
          whereArgs: [row['id']],
        );
        String itemSignature(String? menuItemId, int quantityMilli, Object? notes, List<String> modifiers) =>
            jsonEncode([menuItemId, quantityMilli, normalized(notes), [...modifiers]..sort()]);
        final requestedSignatures = lines
            .map((line) => itemSignature(
                  line.menuItemId,
                  line.quantityMilli,
                  line.notes,
                  line.selectedModifierOptionIds,
                ))
            .toList()
          ..sort();
        final existingSignatures = <String>[];
        for (final item in existingItems) {
          final modifiers = await txn.query(
            'order_item_modifiers',
            columns: ['source_option_id'],
            where: 'order_item_id = ?',
            whereArgs: [item['id']],
          );
          existingSignatures.add(itemSignature(
            item['menu_item_id'] as String?,
            item['quantity_milli'] as int,
            item['notes'],
            modifiers.map((modifier) => modifier['source_option_id'] as String).toList(),
          ));
        }
        existingSignatures.sort();

        final sameHeader = row['order_type'] == orderType &&
            row['table_id'] == tableId &&
            normalized(row['customer_name']) == normalized(customerName) &&
            normalized(row['customer_phone']) == normalized(customerPhone) &&
            normalized(row['notes']) == normalized(notes) &&
            row['discount_paise'] == discountPaise &&
            (row['service_charge_paise'] ?? 0) == serviceChargePaise;
        if (!sameHeader ||
            jsonEncode(requestedSignatures) != jsonEncode(existingSignatures)) {
          throw StateError(
            'This order idempotency key was already used for a different order request.',
          );
        }

        return CreatedOrder(
          id: row['id'] as String,
          orderNumber: row['order_number'] as String,
          totalPaise: row['total_paise'] as int,
          reused: true,
        );
      }

      // Enforce table assignment inside the same SQLite transaction as
      // order creation. UI availability alone is not sufficient: another
      // checkout/device may have claimed the table since it was displayed.
      if (orderType == 'dine_in') {
        final cleanTableId = tableId?.trim();
        if (cleanTableId == null || cleanTableId.isEmpty) {
          throw ArgumentError('Select a dining table for dine-in orders.');
        }
        final tableRows = await txn.query(
          'dining_tables',
          columns: ['id'],
          where: 'id = ? AND is_active = 1',
          whereArgs: [cleanTableId],
          limit: 1,
        );
        if (tableRows.isEmpty) {
          throw StateError('The selected dining table is unavailable or inactive. Refresh tables and try again.');
        }
        final occupiedRows = await txn.rawQuery("""
          SELECT o.id FROM orders o
          WHERE o.status NOT IN ('completed', 'cancelled')
            AND o.table_id IN (
              SELECT member.id FROM dining_tables selected
              JOIN dining_tables member
                ON member.id = selected.id
                OR (selected.merge_group_id IS NOT NULL AND member.merge_group_id = selected.merge_group_id)
              WHERE selected.id = ?
            )
          LIMIT 1
        """, [cleanTableId]);
        if (occupiedRows.isNotEmpty) {
          throw StateError('The selected dining table already has an active order. Choose another table.');
        }
        // A walk-in order must not claim a table during an upcoming booked
        // reservation. Use the standard 90-minute dining window and include
        // every member of a merged group and every table assigned to a
        // multi-table reservation. Seated reservations are allowed so the
        // reserved guests can place their order after being seated.
        final now = _now();
        final reservationRows = await txn.rawQuery("""
          SELECT r.id FROM dining_table_reservations r
          WHERE r.status = 'booked'
            AND r.reservation_at_utc_ms < ?
            AND r.reservation_at_utc_ms + r.duration_minutes * 60000 > ?
            AND (
              r.table_id IN (
                SELECT member.id FROM dining_tables selected
                JOIN dining_tables member
                  ON member.id = selected.id
                  OR (selected.merge_group_id IS NOT NULL AND member.merge_group_id = selected.merge_group_id)
                WHERE selected.id = ?
              )
              OR EXISTS (
                SELECT 1 FROM json_each(COALESCE(r.table_ids_json, '[]')) assigned
                WHERE assigned.value IN (
                  SELECT member.id FROM dining_tables selected
                  JOIN dining_tables member
                    ON member.id = selected.id
                    OR (selected.merge_group_id IS NOT NULL AND member.merge_group_id = selected.merge_group_id)
                  WHERE selected.id = ?
                )
              )
            )
          LIMIT 1
        """, [now + 90 * 60000, now, cleanTableId, cleanTableId]);
        if (reservationRows.isNotEmpty) {
          throw StateError('The selected dining table is reserved during this dining window. Choose another table.');
        }
      } else if (tableId != null) {
        throw ArgumentError('Only dine-in orders can be assigned to a dining table.');
      }

      final deviceId = await _localDeviceId(txn);
      final now = _now();
      final orderId = _id();
      final orderDate = DateTime.fromMillisecondsSinceEpoch(now, isUtc: true).toLocal();
      final orderDateCode = '${orderDate.year.toString().padLeft(4, '0')}${orderDate.month.toString().padLeft(2, '0')}${orderDate.day.toString().padLeft(2, '0')}';
      final orderNumber = kioskOrder
          ? 'KG-$orderDateCode-${orderId.toUpperCase()}'
          : 'KG-$orderDateCode-${now.toString().substring(now.toString().length - 6)}';

      final profileRows = await txn.query('restaurant_profile', where: "id = 'default'", limit: 1);
      final profile = profileRows.isEmpty ? <String, Object?>{} : profileRows.single;
      final gstTreatment = profile['gst_treatment'] as String? ?? 'not_registered';
      final taxMode = profile['tax_mode'] as String? ?? 'exclusive';
      final supplyType = profile['gst_supply_type'] as String? ?? 'intra_state';
      final gstRate = switch (gstTreatment) {
        'restaurant_5' => 500,
        'specified_premises_18' => 1800,
        _ => 0,
      };
      var subtotal = 0;
      var taxTotal = 0;
      final snapshots = <Map<String, Object?>>[];
      final modifierSnapshots = <String, List<Map<String, Object?>>>{};
      for (final line in lines) {
        final menuRows = await txn.query('menu_items',
          where: 'id = ? AND is_available = 1 AND needs_review = 0',
          whereArgs: [line.menuItemId], limit: 1);
        if (menuRows.isEmpty) throw StateError('A selected menu item is unavailable or requires owner review.');
        final menu = menuRows.single;
        final unitPriceBase = menu['price_paise'] as int;
        final taxRate = gstRate;
        final assignedGroups = await txn.rawQuery('''
          SELECT g.id, g.name, g.modifier_type, g.selection_min, g.selection_max
          FROM menu_modifier_groups g
          JOIN menu_item_modifier_groups m ON m.group_id = g.id
          WHERE m.menu_item_id = ? AND g.is_active = 1
        ''', [line.menuItemId]);
        final selectedIds = line.selectedModifierOptionIds.toSet();
        if (selectedIds.length != line.selectedModifierOptionIds.length) {
          throw ArgumentError('A modifier option cannot be selected more than once.');
        }
        final selectedRows = selectedIds.isEmpty ? <Map<String, Object?>>[] : await txn.rawQuery('''
          SELECT o.id, o.name, o.price_delta_paise, o.group_id, g.name AS group_name,
            g.modifier_type
          FROM menu_modifier_options o
          JOIN menu_modifier_groups g ON g.id = o.group_id
          JOIN menu_item_modifier_groups m ON m.group_id = g.id
          WHERE m.menu_item_id = ? AND o.is_available = 1 AND g.is_active = 1
            AND o.id IN (${List.filled(selectedIds.length, '?').join(',')})
        ''', [line.menuItemId, ...selectedIds]);
        if (selectedRows.length != selectedIds.length) {
          throw StateError('A selected modifier is unavailable or is not assigned to this menu item.');
        }
        for (final group in assignedGroups) {
          final count = selectedRows.where((option) => option['group_id'] == group['id']).length;
          if (count < (group['selection_min'] as int) || count > (group['selection_max'] as int)) {
            throw StateError('${group['name']} requires ${group['selection_min']}–${group['selection_max']} selection(s).');
          }
        }
        final modifierTotal = selectedRows.fold<int>(0, (sum, option) => sum + (option['price_delta_paise'] as int));
        final unitPrice = unitPriceBase + modifierTotal;
        final base = _roundDiv(unitPrice * line.quantityMilli, 1000);
        final tax = taxRate == 0 ? 0 : (taxMode == 'inclusive'
            ? _roundDiv(base * taxRate, 10000 + taxRate)
            : _roundDiv(base * taxRate, 10000));
        subtotal += base;
        taxTotal += tax;
        final orderItemId = _id();
        modifierSnapshots[orderItemId] = selectedRows.map((option) => {
          'source_option_id': option['id'],
          'group_name_snapshot': option['group_name'],
          'option_name_snapshot': option['name'],
          'modifier_type': option['modifier_type'],
          'unit_price_delta_paise': option['price_delta_paise'],
          'quantity_milli': 1000,
          'created_at_utc_ms': now,
        }).toList();
        snapshots.add({
          'id': orderItemId,
          'menu_item_id': line.menuItemId,
          'sku_snapshot': menu['sku'] as String?,
          'item_name_snapshot': menu['name'] as String,
          'quantity_milli': line.quantityMilli,
          'unit_price_paise': unitPrice,
          'tax_rate_basis_points': taxRate,
          'discount_paise': 0,
          'line_total_paise': base + (taxMode == 'exclusive' ? tax : 0),
          'notes': line.notes?.trim().isEmpty ?? true ? null : line.notes!.trim(),
          'created_at_utc_ms': now,
        });
      }
      // Decrement tracked menu stock in the same transaction as order creation.
      final quantitiesByItem = <String, int>{};
      for (final line in lines) {
        quantitiesByItem.update(line.menuItemId, (value) => value + line.quantityMilli,
            ifAbsent: () => line.quantityMilli);
      }
      for (final entry in quantitiesByItem.entries) {
        final recipeRows = await txn.query('recipe_components', columns: ['id'],
          where: 'menu_item_id = ?', whereArgs: [entry.key], limit: 1);
        // Recipe-controlled menu items consume ingredients, not a second finished-item balance.
        if (recipeRows.isNotEmpty) continue;
        final stockRows = await txn.query('menu_items',
          columns: ['inventory_enabled', 'stock_quantity_milli', 'sku'],
          where: 'id = ?', whereArgs: [entry.key], limit: 1);
        if (stockRows.isEmpty) throw StateError('Menu item not found.');
        if (stockRows.single['inventory_enabled'] == 1) {
          final current = stockRows.single['stock_quantity_milli'] as int;
          if (current < entry.value) {
            throw StateError('Insufficient stock for a selected item. Available: ${current / 1000}.');
          }
          final after = current - entry.value;
          await txn.update('menu_items', {'stock_quantity_milli': after, 'updated_at_utc_ms': now},
              where: 'id = ?', whereArgs: [entry.key]);
          await txn.insert('stock_movements', {
            'id': _id(), 'menu_item_id': entry.key, 'movement_type': 'sale',
            'quantity_delta_milli': -entry.value, 'stock_after_milli': after,
            'reference_id': orderId, 'idempotency_key': 'sale:$orderId:${entry.key}',
            'reason': 'Order $orderNumber', 'actor_user_id': actor.user.id,
            'created_at_utc_ms': now,
          });
          await txn.insert('sync_queue', {
            'id': _id(), 'entity_type': 'stock_movement', 'entity_id': 'sale:$orderId:${entry.key}',
            'operation': 'upsert',
            'payload_json': jsonEncode({'sku': stockRows.single['sku'], 'movement_type': 'sale',
              'quantity_delta_milli': -entry.value, 'stock_after_milli': after,
              'reference_id': orderId, 'idempotency_key': 'sale:$orderId:${entry.key}',
              'reason': 'Order $orderNumber', 'created_at_utc_ms': now}),
            'idempotency_key': 'stock:sale:$orderId:${entry.key}', 'status': 'pending',
            'attempt_count': 0, 'created_at_utc_ms': now + 1, 'updated_at_utc_ms': now,
          });
        }
      }

      // Deduct recipe ingredients atomically with the order. Quantities are
      // rounded up to the smallest stored milli-unit so fractional use is never under-counted.
      final ingredientUsage = <String, int>{};
      for (final line in lines) {
        final components = await txn.query('recipe_components',
          where: 'menu_item_id = ?', whereArgs: [line.menuItemId]);
        for (final component in components) {
          final perUnit = component['quantity_per_menu_unit_milli'] as int;
          if (perUnit > 9000000000000000 ~/ line.quantityMilli) {
            throw StateError('Recipe quantity is too large to calculate safely.');
          }
          final required = (perUnit * line.quantityMilli + 999) ~/ 1000;
          final ingredientId = component['ingredient_id'] as String;
          ingredientUsage.update(ingredientId, (value) => value + required,
            ifAbsent: () => required);
        }
      }
      for (final entry in ingredientUsage.entries) {
        final rows = await txn.query('ingredients',
          columns: ['name', 'stock_quantity_milli', 'is_active'],
          where: 'id = ?', whereArgs: [entry.key], limit: 1);
        if (rows.isEmpty || rows.single['is_active'] != 1) {
          throw StateError('A recipe ingredient is missing or inactive.');
        }
        final current = rows.single['stock_quantity_milli'] as int;
        if (current < entry.value) {
          throw StateError('Insufficient ingredient stock for ${rows.single['name']}. Available: ${current / 1000}.');
        }
        final after = current - entry.value;
        final movementKey = 'recipe-sale:$orderId:${entry.key}';
        await txn.update('ingredients', {'stock_quantity_milli': after, 'updated_at_utc_ms': now},
          where: 'id = ?', whereArgs: [entry.key]);
        await txn.insert('ingredient_movements', {
          'id': _id(), 'ingredient_id': entry.key, 'movement_type': 'recipe_sale',
          'quantity_delta_milli': -entry.value, 'stock_after_milli': after,
          'reference_id': orderId, 'idempotency_key': movementKey,
          'reason': 'Order $orderNumber', 'actor_user_id': actor.user.id,
          'created_at_utc_ms': now,
        });
        await txn.insert('sync_queue', {
          'id': _id(), 'entity_type': 'ingredient_movement', 'entity_id': movementKey,
          'operation': 'upsert',
          'payload_json': jsonEncode({
            'ingredient_id': entry.key, 'movement_type': 'recipe_sale',
            'quantity_delta_milli': -entry.value, 'stock_after_milli': after,
            'reference_id': orderId, 'idempotency_key': movementKey,
            'reason': 'Order $orderNumber', 'created_at_utc_ms': now,
          }),
          'idempotency_key': 'ingredient:$movementKey', 'status': 'pending',
          'attempt_count': 0, 'created_at_utc_ms': now + 2, 'updated_at_utc_ms': now,
        });
      }

      if (discountPaise > subtotal) throw ArgumentError('Discount cannot exceed the item subtotal.');
      final taxableAfterDiscount = subtotal - discountPaise;
      final adjustedTax = gstRate == 0 || taxableAfterDiscount == 0 ? 0
          : (taxMode == 'inclusive'
              ? _roundDiv(taxableAfterDiscount * gstRate, 10000 + gstRate)
              : _roundDiv(taxTotal * taxableAfterDiscount, subtotal));
      final cgst = supplyType == 'intra_state' ? adjustedTax ~/ 2 : 0;
      final sgst = supplyType == 'intra_state' ? adjustedTax - cgst : 0;
      final igst = supplyType == 'inter_state' ? adjustedTax : 0;
      final total = taxableAfterDiscount + (taxMode == 'exclusive' ? adjustedTax : 0) + serviceChargePaise;
      await txn.insert('orders', {
        'id': orderId, 'order_number': orderNumber, 'order_type': orderType,
        'source_channel': kioskOrder ? 'kiosk' : 'pos',
        'table_id': tableId, 'customer_name': customerName?.trim(), 'customer_phone': customerPhone?.trim(),
        'status': 'placed', 'payment_status': 'unpaid', 'subtotal_paise': subtotal,
        'discount_paise': discountPaise, 'service_charge_paise': serviceChargePaise,
        'tax_paise': adjustedTax, 'cgst_paise': cgst, 'sgst_paise': sgst,
        'igst_paise': igst, 'gst_rate_basis_points': gstRate,
        'gst_treatment': gstTreatment, 'gst_tax_mode': taxMode, 'total_paise': total,
        'notes': notes?.trim(), 'idempotency_key': key, 'device_id': deviceId,
        'created_by_user_id': actor.user.id, 'created_at_utc_ms': now, 'updated_at_utc_ms': now,
      });
      for (final snapshot in snapshots) {
        await txn.insert('order_items', {'order_id': orderId, ...snapshot});
        for (final modifier in modifierSnapshots[snapshot['id']] ?? const <Map<String, Object?>>[]) {
          await txn.insert('order_item_modifiers', {'id': _id(), 'order_item_id': snapshot['id'], ...modifier});
        }
      }

      // Route each order line to its configured active kitchen station.
      // Unassigned/legacy menu items safely fall back to the seeded Main Kitchen.
      final defaultStations = await txn.query(
        'kitchen_stations',
        columns: ['id'],
        where: 'name = ? COLLATE NOCASE AND is_active = 1',
        whereArgs: ['Main Kitchen'],
        limit: 1,
      );
      if (defaultStations.isEmpty) {
        throw StateError('No active Main Kitchen station is configured.');
      }
      final defaultStationId = defaultStations.single['id'] as String;
      final stationItems = <String, List<Map<String, Object?>>>{};
      for (final snapshot in snapshots) {
        final assignments = await txn.rawQuery('''
          SELECT s.id FROM menu_item_kitchen_stations m
          JOIN kitchen_stations s ON s.id = m.station_id
          WHERE m.menu_item_id = ? AND s.is_active = 1
          LIMIT 1
        ''', [snapshot['menu_item_id']]);
        final stationId = assignments.isEmpty
            ? defaultStationId
            : assignments.single['id'] as String;
        stationItems.putIfAbsent(stationId, () => []).add(snapshot);
      }
      final stationRows = await txn.query(
        'kitchen_stations',
        columns: ['id', 'name'],
        where: 'is_active = 1',
      );
      final stationNames = {
        for (final station in stationRows)
          station['id'] as String: station['name'] as String,
      };
      for (final entry in stationItems.entries) {
        final stationId = entry.key;
        final normalizedStationCode = (stationNames[stationId] ?? 'KITCHEN')
            .toUpperCase()
            .replaceAll(RegExp(r'[^A-Z0-9]+'), '');
        final stationCode = normalizedStationCode.isEmpty
            ? 'KITCHEN'
            : normalizedStationCode.substring(
                0, normalizedStationCode.length > 8 ? 8 : normalizedStationCode.length);
        final ticketId = _id();
        final ticketNumber = 'KOT-$orderNumber-$stationCode';
        await txn.insert('kot_tickets', {
          'id': ticketId,
          'order_id': orderId,
          'ticket_number': ticketNumber,
          'station_id': stationId,
          'status': 'queued',
          'fired_at_utc_ms': now,
          'prep_target_minutes': 15,
          'created_at_utc_ms': now,
          'updated_at_utc_ms': now,
        });
        final kotItemIds = <String>[];
        for (final snapshot in entry.value) {
          final kotItemId = _id();
          kotItemIds.add(kotItemId);
          await txn.insert('kot_items', {
            'id': kotItemId,
            'kot_ticket_id': ticketId,
            'order_item_id': snapshot['id'],
            'quantity_milli': snapshot['quantity_milli'],
            'status': 'queued',
            'updated_at_utc_ms': now,
          });
        }
        await txn.insert('kot_ticket_events', {
          'id': _id(),
          'kot_ticket_id': ticketId,
          'event_type': 'fired',
          'payload_json': jsonEncode({
            'order_id': orderId,
            'order_number': orderNumber,
            'station_id': stationId,
            'item_count': kotItemIds.length,
          }),
          'idempotency_key': 'kot-fired:$ticketId',
          'actor_user_id': actor.user.id,
          'created_at_utc_ms': now,
        });
      }
      // Include the exact local KOT identities in the parent order event.
      // The cloud uses these source IDs so later item/ticket status events
      // update the same records instead of creating parallel tickets.
      final kotTicketRows = await txn.query(
        'kot_tickets',
        where: 'order_id = ?',
        whereArgs: [orderId],
        orderBy: 'created_at_utc_ms ASC, id ASC',
      );
      final kotTicketSnapshots = <Map<String, Object?>>[];
      for (final ticket in kotTicketRows) {
        final ticketItems = await txn.query(
          'kot_items',
          where: 'kot_ticket_id = ?',
          whereArgs: [ticket['id']],
          orderBy: 'id ASC',
        );
        final stationRows = await txn.query(
          'kitchen_stations',
          columns: ['name'],
          where: 'id = ?',
          whereArgs: [ticket['station_id']],
          limit: 1,
        );
        kotTicketSnapshots.add({
          'id': ticket['id'],
          'ticket_number': ticket['ticket_number'],
          'station_id': ticket['station_id'],
          'station_name': stationRows.isEmpty ? 'Main Kitchen' : stationRows.single['name'],
          'status': ticket['status'],
          'items': ticketItems.map((item) => {
            'id': item['id'],
            'order_item_id': item['order_item_id'],
            'quantity_milli': item['quantity_milli'],
            'status': item['status'],
          }).toList(),
        });
      }
      final payload = jsonEncode({
        'id': orderId, 'order_number': orderNumber, 'order_type': orderType,
        'table_id': tableId, 'customer_name': customerName?.trim(),
        'customer_phone': customerPhone?.trim(), 'notes': notes?.trim(),
        'subtotal_paise': subtotal, 'discount_paise': discountPaise,
        'service_charge_paise': serviceChargePaise, 'tax_paise': adjustedTax,
        'cgst_paise': cgst, 'sgst_paise': sgst, 'igst_paise': igst,
        'gst_rate_basis_points': gstRate, 'gst_treatment': gstTreatment,
        'gst_tax_mode': taxMode, 'total_paise': total, 'created_at_utc_ms': now, 'items': snapshots.map((item) => {...item, 'modifiers': modifierSnapshots[item['id']] ?? const []}).toList(), 'kot_tickets': kotTicketSnapshots,
      });
      await txn.insert('sync_queue', {
        'id': _id(), 'entity_type': 'order', 'entity_id': orderId, 'operation': 'upsert',
        'payload_json': payload, 'idempotency_key': 'order:$key', 'status': 'pending',
        'attempt_count': 0, 'created_at_utc_ms': now, 'updated_at_utc_ms': now,
      });
      await txn.insert('audit_logs', {
        'id': _id(), 'actor_user_id': actor.user.id, 'action': 'order_created',
        'entity_type': 'order', 'entity_id': orderId,
        'details_json': jsonEncode({'order_number': orderNumber, 'total_paise': total}),
        'created_at_utc_ms': now,
      });
      return CreatedOrder(id: orderId, orderNumber: orderNumber, totalPaise: total, reused: false);
    });
  }


  /// Allocates an outlet-scoped sequential customer token exactly once.
  /// Retrying with the same order returns its original token.
  Future<int> assignKioskToken({
    required AuthSession actor,
    required String orderId,
    required String outletId,
    required String paymentPreference,
    int? authoritativeToken,
    String? businessDayOverride,
  }) async {
    final cleanOutlet = outletId.trim().isEmpty ? 'default' : outletId.trim();
    if (!['pay_at_counter', 'cash_at_counter'].contains(paymentPreference)) {
      throw ArgumentError('Unsupported kiosk payment preference.');
    }
    final db = await _database.database;
    return db.transaction((txn) async {
      await _requireActiveActor(txn, actor);
      final orders = await txn.query('orders', where: 'id = ?', whereArgs: [orderId], limit: 1);
      if (orders.isEmpty) throw StateError('Kiosk order not found.');
      final order = orders.single;
      final existingToken = order['kiosk_token'] as int?;
      if (existingToken != null) return existingToken;

      final localNow = DateTime.now();
      final businessDay = businessDayOverride ??
          '${localNow.year.toString().padLeft(4, '0')}-${localNow.month.toString().padLeft(2, '0')}-${localNow.day.toString().padLeft(2, '0')}';
      final now = _now();
      late final int token;
      if (authoritativeToken != null) {
        if (authoritativeToken <= 0) throw ArgumentError('Invalid server-issued kiosk token.');
        token = authoritativeToken;
        await txn.insert('kiosk_token_sequences', {
          'outlet_id': cleanOutlet, 'business_day': businessDay,
          'last_token': token, 'updated_at_utc_ms': now,
        }, conflictAlgorithm: ConflictAlgorithm.ignore);
        await txn.rawUpdate('''UPDATE kiosk_token_sequences
          SET last_token = CASE WHEN last_token < ? THEN ? ELSE last_token END,
              updated_at_utc_ms = ?
          WHERE outlet_id = ? AND business_day = ?''',
          [token, token, now, cleanOutlet, businessDay]);
      } else {
        await txn.insert('kiosk_token_sequences', {
          'outlet_id': cleanOutlet, 'business_day': businessDay,
          'last_token': 0, 'updated_at_utc_ms': now,
        }, conflictAlgorithm: ConflictAlgorithm.ignore);
        await txn.rawUpdate('''UPDATE kiosk_token_sequences
          SET last_token = last_token + 1, updated_at_utc_ms = ?
          WHERE outlet_id = ? AND business_day = ?''', [now, cleanOutlet, businessDay]);
        final sequence = await txn.query('kiosk_token_sequences',
          columns: ['last_token'],
          where: 'outlet_id = ? AND business_day = ?',
          whereArgs: [cleanOutlet, businessDay], limit: 1);
        token = sequence.single['last_token'] as int;
      }
      await txn.update('orders', {
        'kiosk_token': token,
        'kiosk_outlet_id': cleanOutlet,
        'kiosk_business_day': businessDay,
        'source_channel': 'kiosk',
        'kiosk_payment_preference': paymentPreference,
        'updated_at_utc_ms': now,
      }, where: 'id = ? AND kiosk_token IS NULL', whereArgs: [orderId]);
      await txn.insert('sync_queue', {
        'id': _id(), 'entity_type': 'order', 'entity_id': orderId,
        'operation': 'upsert',
        'payload_json': jsonEncode({
          'id': orderId, 'kiosk_token': token,
          'kiosk_outlet_id': cleanOutlet, 'kiosk_business_day': businessDay,
          'source_channel': 'kiosk', 'kiosk_payment_preference': paymentPreference,
          'updated_at_utc_ms': now,
        }),
        'idempotency_key': 'kiosk-token:$orderId',
        'status': 'pending', 'attempt_count': 0,
        'created_at_utc_ms': now, 'updated_at_utc_ms': now,
      }, conflictAlgorithm: ConflictAlgorithm.ignore);
      return token;
    });
  }

  /// Read-only customer-facing status snapshot for the order just placed.
  Future<Map<String, Object?>?> getKioskOrderStatus({
    required AuthSession actor,
    required String orderId,
  }) async {
    final db = await _database.database;
    return db.transaction((txn) async {
      await _requireActiveActor(txn, actor);
      final rows = await txn.rawQuery('''
        SELECT o.id, o.order_number, o.kiosk_token, o.order_type,
          o.payment_status, o.kiosk_payment_preference, o.total_paise,
          o.created_at_utc_ms, t.name AS table_name,
          CASE
            WHEN o.status = 'cancelled' THEN 'cancelled'
            WHEN o.status IN ('completed','served') THEN 'completed'
            WHEN EXISTS (SELECT 1 FROM kot_tickets k WHERE k.order_id = o.id AND k.status = 'preparing') THEN 'preparing'
            WHEN EXISTS (SELECT 1 FROM kot_tickets k WHERE k.order_id = o.id)
              AND NOT EXISTS (SELECT 1 FROM kot_tickets k WHERE k.order_id = o.id AND k.status IN ('queued','preparing'))
              THEN 'ready'
            WHEN EXISTS (SELECT 1 FROM kot_tickets k WHERE k.order_id = o.id) THEN 'accepted'
            ELSE 'received'
          END AS status
        FROM orders o
        LEFT JOIN dining_tables t ON t.id = o.table_id
        WHERE o.id = ? AND o.source_channel = 'kiosk' LIMIT 1
      ''', [orderId]);
      return rows.isEmpty ? null : Map<String, Object?>.from(rows.single);
    });
  }

  Future<String> recordPayment({
    required AuthSession actor,
    required String orderId,
    required String idempotencyKey,
    required String method,
    required int amountPaise,
    String? referenceNumber,
    String paymentProvider = 'manual',
    String? providerIntentId,
  }) async {
    final key = idempotencyKey.trim();
    if (key.isEmpty) throw ArgumentError('An idempotency key is required.');
    if (!['cash', 'upi', 'card', 'other'].contains(method)) throw ArgumentError('Invalid payment method.');
    if (!['manual', 'razorpay'].contains(paymentProvider) ||
        (paymentProvider == 'razorpay' && method != 'other')) {
      throw ArgumentError('Invalid payment provider for this payment method.');
    }
    if (amountPaise <= 0) throw ArgumentError('Payment amount must be greater than zero.');
    final db = await _database.database;
    return db.transaction((txn) async {
      await _requireActiveActor(txn, actor);
      if (!actor.can(PosPermission.collectPayments)) {
        throw const AuthException('You do not have permission to collect payments.');
      }
      final prior = await txn.query('payments', where: 'idempotency_key = ?', whereArgs: [key], limit: 1);
      if (prior.isNotEmpty) {
        final row = prior.single;
        String? normalizedReference(String? value) {
          final trimmed = value?.trim();
          return trimmed == null || trimmed.isEmpty ? null : trimmed;
        }

        if (row['order_id'] != orderId || row['bill_id'] != null ||
            row['payment_method'] != method ||
            row['payment_provider'] != paymentProvider ||
            row['provider_intent_id'] != providerIntentId ||
            row['amount_paise'] != amountPaise ||
            normalizedReference(row['reference_number'] as String?) !=
                normalizedReference(referenceNumber)) {
          throw StateError('This payment idempotency key was already used for a different payment.');
        }
        return row['id'] as String;
      }
      final orders = await txn.query('orders', where: 'id = ?', whereArgs: [orderId], limit: 1);
      if (orders.isEmpty) throw StateError('Order not found.');
      final order = orders.single;
      final splitBills = await txn.query('split_bills', columns: ['id'],
        where: 'order_id = ?', whereArgs: [orderId], limit: 1);
      if (splitBills.isNotEmpty) {
        throw StateError('This order has split bills. Record payments against the individual bills.');
      }
      if (order['status'] == 'cancelled') throw StateError('Cannot pay a cancelled order.');
      if (order['payment_status'] == 'refunded') throw StateError('Cannot pay a refunded order.');
      final paidRows = await txn.rawQuery(
        "SELECT COALESCE(SUM(amount_paise), 0) AS paid FROM payments WHERE order_id = ? AND status = 'captured'",
        [orderId]);
      final paid = paidRows.single['paid'] as int;
      final outstanding = (order['total_paise'] as int) - paid;
      if (amountPaise > outstanding) throw ArgumentError('Payment exceeds the outstanding balance.');
      final now = _now();
      final deviceId = await _localDeviceId(txn);
      final paymentId = _id();
      await txn.insert('payments', {
        'id': paymentId, 'order_id': orderId, 'payment_method': method,
        'payment_provider': paymentProvider,
        'provider_intent_id': providerIntentId,
        'amount_paise': amountPaise, 'reference_number': referenceNumber?.trim(),
        'status': 'captured', 'idempotency_key': key, 'device_id': deviceId,
        'created_at_utc_ms': now,
      });
      final newPaid = paid + amountPaise;
      final paymentStatus = newPaid == order['total_paise'] ? 'paid' : 'partial';
      await txn.update('orders', {
        'payment_status': paymentStatus, 'updated_at_utc_ms': now,
      }, where: 'id = ?', whereArgs: [orderId]);
      await txn.insert('sync_queue', {
        'id': _id(), 'entity_type': 'payment', 'entity_id': paymentId, 'operation': 'upsert',
        'payload_json': jsonEncode({'id': paymentId, 'order_id': orderId, 'method': method,
          'provider': paymentProvider, 'provider_intent_id': providerIntentId,
          'amount_paise': amountPaise,
          'reference_number': referenceNumber, 'created_at_utc_ms': now}),
        'idempotency_key': 'payment:$key', 'status': 'pending', 'attempt_count': 0,
        'created_at_utc_ms': now, 'updated_at_utc_ms': now,
      });
      await txn.insert('audit_logs', {
        'id': _id(), 'actor_user_id': actor.user.id, 'action': 'payment_captured',
        'entity_type': 'payment', 'entity_id': paymentId,
        'details_json': jsonEncode({'order_id': orderId, 'amount_paise': amountPaise,
          'method': method, 'provider': paymentProvider}),
        'created_at_utc_ms': now,
      });
      return paymentId;
    });
  }


  /// Returns kitchen tickets with their parent order and optional table name.
  Future<List<Map<String, Object?>>> getKitchenTickets({
    required AuthSession actor,
    bool activeOnly = true,
    String? stationId,
    bool kioskOnly = false,
  }) async {
    final db = await _database.database;
    return db.transaction((txn) async {
      await _requireKitchenReadAccess(txn, actor);
      final filters = <String>[];
      final args = <Object?>[];
      if (activeOnly) filters.add("k.status NOT IN ('served', 'cancelled')");
      if (kioskOnly) filters.add("o.source_channel = 'kiosk'");
      if (stationId != null) {
        filters.add('k.station_id = ?');
        args.add(stationId);
      }
      final where = filters.isEmpty ? '' : 'WHERE ${filters.join(' AND ')}';
      return txn.rawQuery('''
        SELECT k.id, k.order_id, k.ticket_number, k.status AS kot_status,
          k.kitchen_note, k.created_at_utc_ms, k.fired_at_utc_ms,
          k.completed_at_utc_ms, k.prep_target_minutes, k.station_id,
          s.name AS station_name, o.order_number, o.order_type,
          o.status AS order_status, o.notes AS order_notes, o.table_id,
          o.source_channel, o.kiosk_token, t.name AS table_name
        FROM kot_tickets k
        JOIN orders o ON o.id = k.order_id
        LEFT JOIN kitchen_stations s ON s.id = k.station_id
        LEFT JOIN dining_tables t ON t.id = o.table_id
        $where
        ORDER BY CASE k.status WHEN 'queued' THEN 0 WHEN 'preparing' THEN 1
          WHEN 'ready' THEN 2 ELSE 3 END, k.created_at_utc_ms ASC
      ''', args);
    });
  }

  Future<List<Map<String, Object?>>> getKitchenStations({
    required AuthSession actor,
  }) async {
    final db = await _database.database;
    return db.transaction((txn) async {
      await _requireKitchenReadAccess(txn, actor);
      return txn.query('kitchen_stations',
        where: 'is_active = 1',
        orderBy: 'sort_order ASC, name COLLATE NOCASE ASC');
    });
  }

  Future<List<Map<String, Object?>>> getKitchenTicketItems({
    required AuthSession actor,
    required String ticketId,
  }) async {
    final db = await _database.database;
    return db.transaction((txn) async {
      await _requireKitchenReadAccess(txn, actor);
      final ticket = await txn.query('kot_tickets',
        columns: ['id'], where: 'id = ?', whereArgs: [ticketId], limit: 1);
      if (ticket.isEmpty) return <Map<String, Object?>>[];
      return txn.rawQuery('''
        SELECT ki.id, ki.quantity_milli, ki.status, oi.item_name_snapshot,
          oi.notes,
          (SELECT e.reason FROM kot_ticket_events e WHERE e.kot_item_id = ki.id
            AND e.reason IS NOT NULL
            ORDER BY e.created_at_utc_ms DESC, e.id DESC LIMIT 1) AS last_change_reason,
          (SELECT e.event_type FROM kot_ticket_events e WHERE e.kot_item_id = ki.id
            AND e.reason IS NOT NULL
            ORDER BY e.created_at_utc_ms DESC, e.id DESC LIMIT 1) AS last_change_type,
          (SELECT json_extract(e.payload_json, '\$.kitchen_note')
            FROM kot_ticket_events e WHERE e.kot_item_id = ki.id
            AND e.event_type = 'item_modified'
            ORDER BY e.created_at_utc_ms DESC, e.id DESC LIMIT 1) AS last_change_note,
          (SELECT GROUP_CONCAT(m.group_name_snapshot || ': ' || m.option_name_snapshot, ', ')
            FROM order_item_modifiers m WHERE m.order_item_id = oi.id) AS modifiers
        FROM kot_items ki
        JOIN order_items oi ON oi.id = ki.order_item_id
        WHERE ki.kot_ticket_id = ?
        ORDER BY oi.created_at_utc_ms ASC
      ''', [ticketId]);
    });
  }

  /// Kitchen staff can advance a ticket one step at a time. Every transition
  /// updates its items, order lifecycle, audit trail and offline sync queue
  /// in one SQLite transaction.
  Future<void> updateKitchenTicketStatus({
    required AuthSession actor,
    required String ticketId,
    required String status,
  }) async {
    if (!actor.can(PosPermission.updateKitchenStatus)) {
      throw const AuthException('You do not have permission to update kitchen item status.');
    }
    const transitions = {
      'queued': 'preparing',
      'preparing': 'ready',
      'ready': 'served',
    };
    if (!transitions.values.contains(status)) {
      throw ArgumentError('Unsupported kitchen status.');
    }
    final db = await _database.database;
    await db.transaction((txn) async {
      await _requireActiveActor(txn, actor);
      final tickets = await txn.query('kot_tickets',
        where: 'id = ?', whereArgs: [ticketId], limit: 1);
      if (tickets.isEmpty) throw StateError('Kitchen ticket not found.');
      final ticket = tickets.single;
      final current = ticket['status'] as String;
      if (transitions[current] != status) {
        throw StateError('Ticket cannot move from $current to $status.');
      }
      final now = _now();
      await txn.update('kot_tickets', {
        'status': status,
        'updated_at_utc_ms': now,
        if (status == 'served') 'completed_at_utc_ms': now,
      }, where: 'id = ?', whereArgs: [ticketId]);
      final kotItems = await txn.query(
        'kot_items',
        columns: ['id', 'status'],
        where: 'kot_ticket_id = ?',
        whereArgs: [ticketId],
      );
      for (final item in kotItems) {
        final itemId = item['id'] as String;
        await txn.update('kot_items', {
          'status': status,
          'updated_at_utc_ms': now,
          if (status == 'preparing') 'started_at_utc_ms': now,
          if (status == 'ready') 'ready_at_utc_ms': now,
          if (status == 'served') 'served_at_utc_ms': now,
        }, where: 'id = ?', whereArgs: [itemId]);
        final eventType = status == 'preparing'
            ? 'item_started'
            : status == 'ready' ? 'item_ready' : 'item_served';
        await txn.insert('kot_ticket_events', {
          'id': _id(),
          'kot_ticket_id': ticketId,
          'kot_item_id': itemId,
          'event_type': eventType,
          'payload_json': jsonEncode({'status': status}),
          'idempotency_key': 'kot-item:$itemId:$status',
          'actor_user_id': actor.user.id,
          'created_at_utc_ms': now,
        });
      }
      // Aggregate all station tickets before advancing the parent order. One
      // station becoming ready must not mark an order ready while another cooks.
      final siblingTickets = await txn.query(
        'kot_tickets',
        columns: ['status'],
        where: 'order_id = ?',
        whereArgs: [ticket['order_id']],
      );
      final statuses = siblingTickets.map((row) => row['status'] as String).toList();
      final orderStatus = statuses.every((value) => value == 'served')
          ? 'served'
          : statuses.every((value) => value == 'ready' || value == 'served')
              ? 'ready'
              : statuses.any((value) => value == 'preparing')
                  ? 'preparing'
                  : 'placed';
      await txn.update('orders', {
        'status': orderStatus, 'updated_at_utc_ms': now,
      }, where: 'id = ?', whereArgs: [ticket['order_id']]);
      await txn.insert('sync_queue', {
        'id': _id(), 'entity_type': 'kot_ticket', 'entity_id': ticketId,
        'operation': 'upsert',
        'payload_json': jsonEncode({'id': ticketId, 'order_id': ticket['order_id'],
          'station_id': ticket['station_id'],
          'status': status, 'updated_at_utc_ms': now}),
        'idempotency_key': 'kot:$ticketId:$status', 'status': 'pending',
        'attempt_count': 0, 'created_at_utc_ms': now, 'updated_at_utc_ms': now,
      });
      await txn.insert('audit_logs', {
        'id': _id(), 'actor_user_id': actor.user.id,
        'action': 'kot_status_changed', 'entity_type': 'kot_ticket',
        'entity_id': ticketId,
        'details_json': jsonEncode({'from': current, 'to': status}),
        'created_at_utc_ms': now,
      });
    });
  }

  /// Advances one kitchen item without changing the state of its siblings.
  /// Every transition is recorded as an immutable event and queued for sync.
  Future<void> updateKitchenItemStatus({
    required AuthSession actor,
    required String kotItemId,
    required String status,
  }) async {
    if (!actor.can(PosPermission.updateKitchenStatus)) {
      throw const AuthException('You do not have permission to update kitchen item status.');
    }
    const transitions = {
      'queued': 'preparing',
      'preparing': 'ready',
      'ready': 'served',
    };
    if (!transitions.values.contains(status)) {
      throw ArgumentError('Unsupported kitchen item status.');
    }
    final db = await _database.database;
    await db.transaction((txn) async {
      await _requireActiveActor(txn, actor);
      final rows = await txn.rawQuery('''
        SELECT ki.*, kt.order_id, kt.status AS ticket_status
        FROM kot_items ki JOIN kot_tickets kt ON kt.id = ki.kot_ticket_id
        WHERE ki.id = ? LIMIT 1
      ''', [kotItemId]);
      if (rows.isEmpty) throw StateError('Kitchen item not found.');
      final item = rows.single;
      final current = item['status'] as String;
      if (current == status) return;
      if (transitions[current] != status) {
        throw StateError('Kitchen item cannot move from $current to $status.');
      }
      final now = _now();
      await txn.update('kot_items', {
        'status': status,
        'updated_at_utc_ms': now,
        if (status == 'preparing') 'started_at_utc_ms': now,
        if (status == 'ready') 'ready_at_utc_ms': now,
        if (status == 'served') 'served_at_utc_ms': now,
      }, where: 'id = ?', whereArgs: [kotItemId]);
      final eventType = status == 'preparing'
          ? 'item_started'
          : status == 'ready' ? 'item_ready' : 'item_served';
      await txn.insert('kot_ticket_events', {
        'id': _id(), 'kot_ticket_id': item['kot_ticket_id'],
        'kot_item_id': kotItemId, 'event_type': eventType,
        'payload_json': jsonEncode({'from': current, 'to': status}),
        'idempotency_key': 'kot-item:$kotItemId:$status',
        'actor_user_id': actor.user.id, 'created_at_utc_ms': now,
      });
      await _recalculateKitchenState(txn, item['kot_ticket_id'] as String,
          item['order_id'] as String, now);
      await txn.insert('sync_queue', {
        'id': _id(), 'entity_type': 'kot_item_status', 'entity_id': kotItemId,
        'operation': 'upsert',
        'payload_json': jsonEncode({
          'id': kotItemId, 'ticket_id': item['kot_ticket_id'],
          'order_id': item['order_id'], 'order_item_id': item['order_item_id'], 'status': status,
          'updated_at_utc_ms': now,
        }),
        'idempotency_key': 'kot-item-sync:$kotItemId:$status',
        'status': 'pending', 'attempt_count': 0,
        'created_at_utc_ms': now, 'updated_at_utc_ms': now,
      });
      await txn.insert('audit_logs', {
        'id': _id(), 'actor_user_id': actor.user.id,
        'action': 'kot_item_status_changed', 'entity_type': 'kot_item',
        'entity_id': kotItemId,
        'details_json': jsonEncode({'from': current, 'to': status}),
        'created_at_utc_ms': now,
      });
    });
  }

  /// Cancels a single unserved KOT item; the reason remains in the event log.
  Future<void> cancelKitchenItem({
    required AuthSession actor,
    required String kotItemId,
    required String reason,
  }) async {
    if (!actor.can(PosPermission.updateKitchenStatus)) {
      throw const AuthException('You do not have permission to cancel kitchen items.');
    }
    final cleanReason = reason.trim();
    if (cleanReason.isEmpty) throw ArgumentError('A cancellation reason is required.');
    if (cleanReason.length > 500) throw ArgumentError('Cancellation reason is too long.');
    final db = await _database.database;
    await db.transaction((txn) async {
      await _requireActiveActor(txn, actor);
      final rows = await txn.rawQuery('''
        SELECT ki.*, kt.order_id FROM kot_items ki
        JOIN kot_tickets kt ON kt.id = ki.kot_ticket_id
        WHERE ki.id = ? LIMIT 1
      ''', [kotItemId]);
      if (rows.isEmpty) throw StateError('Kitchen item not found.');
      final item = rows.single;
      final current = item['status'] as String;
      if (current == 'cancelled') return;
      if (current == 'served') throw StateError('A served kitchen item cannot be cancelled.');
      final orderRows = await txn.query('orders', columns: ['payment_status', 'status'],
        where: 'id = ?', whereArgs: [item['order_id']], limit: 1);
      if (orderRows.isEmpty || orderRows.single['payment_status'] != 'unpaid' ||
          orderRows.single['status'] == 'completed') {
        throw StateError('Only unpaid, incomplete order items can be cancelled.');
      }
      final now = _now();
      await txn.update('kot_items', {
        'status': 'cancelled', 'updated_at_utc_ms': now,
      }, where: 'id = ?', whereArgs: [kotItemId]);
      await txn.insert('kot_ticket_events', {
        'id': _id(), 'kot_ticket_id': item['kot_ticket_id'],
        'kot_item_id': kotItemId, 'event_type': 'item_cancelled',
        'reason': cleanReason,
        'payload_json': jsonEncode({'from': current, 'to': 'cancelled', 'reason': cleanReason}),
        'idempotency_key': 'kot-item:$kotItemId:cancelled',
        'actor_user_id': actor.user.id, 'created_at_utc_ms': now,
      });
      await _recalculateKitchenState(txn, item['kot_ticket_id'] as String,
          item['order_id'] as String, now);
      await txn.insert('sync_queue', {
        'id': _id(), 'entity_type': 'kot_item_cancelled', 'entity_id': kotItemId,
        'operation': 'upsert',
        'payload_json': jsonEncode({
          'id': kotItemId, 'ticket_id': item['kot_ticket_id'],
          'order_id': item['order_id'], 'order_item_id': item['order_item_id'], 'reason': cleanReason,
          'updated_at_utc_ms': now,
        }),
        'idempotency_key': 'kot-item-sync:$kotItemId:cancelled',
        'status': 'pending', 'attempt_count': 0,
        'created_at_utc_ms': now, 'updated_at_utc_ms': now,
      });
      await txn.insert('audit_logs', {
        'id': _id(), 'actor_user_id': actor.user.id,
        'action': 'kot_item_cancelled', 'entity_type': 'kot_item',
        'entity_id': kotItemId,
        'details_json': jsonEncode({'reason': cleanReason}),
        'created_at_utc_ms': now,
      });
    });
  }

  /// Issues a traceable quantity/instruction modification for an unserved item.
  /// The original order/bill snapshot is preserved; only the KOT instruction changes.
  Future<void> modifyKitchenItem({
    required AuthSession actor,
    required String kotItemId,
    required int quantityMilli,
    required String reason,
    String? kitchenNote,
  }) async {
    if (!actor.can(PosPermission.updateKitchenStatus)) {
      throw const AuthException('You do not have permission to modify kitchen items.');
    }
    final cleanReason = reason.trim();
    final cleanNote = kitchenNote?.trim();
    if (quantityMilli <= 0) throw ArgumentError('Quantity must be greater than zero.');
    if (cleanReason.isEmpty) throw ArgumentError('A modification reason is required.');
    if (cleanReason.length > 500 || (cleanNote?.length ?? 0) > 500) {
      throw ArgumentError('Modification text is too long.');
    }
    final db = await _database.database;
    await db.transaction((txn) async {
      await _requireActiveActor(txn, actor);
      final rows = await txn.rawQuery('''
        SELECT ki.*, kt.order_id FROM kot_items ki
        JOIN kot_tickets kt ON kt.id = ki.kot_ticket_id
        WHERE ki.id = ? LIMIT 1
      ''', [kotItemId]);
      if (rows.isEmpty) throw StateError('Kitchen item not found.');
      final item = rows.single;
      if (['ready', 'served', 'cancelled'].contains(item['status'])) {
        throw StateError('Ready, served, or cancelled items cannot be modified.');
      }
      final oldQuantity = item['quantity_milli'] as int;
      final now = _now();
      await txn.update('kot_items', {
        'quantity_milli': quantityMilli,
        'updated_at_utc_ms': now,
      }, where: 'id = ?', whereArgs: [kotItemId]);
      await txn.insert('kot_ticket_events', {
        'id': _id(), 'kot_ticket_id': item['kot_ticket_id'],
        'kot_item_id': kotItemId, 'event_type': 'item_modified',
        'reason': cleanReason,
        'payload_json': jsonEncode({
          'old_quantity_milli': oldQuantity,
          'quantity_milli': quantityMilli,
          'kitchen_note': cleanNote,
          'reason': cleanReason,
        }),
        'idempotency_key': 'kot-item:$kotItemId:modified:$now',
        'actor_user_id': actor.user.id, 'created_at_utc_ms': now,
      });
      await txn.insert('sync_queue', {
        'id': _id(), 'entity_type': 'kot_item_modified', 'entity_id': kotItemId,
        'operation': 'upsert',
        'payload_json': jsonEncode({
          'id': kotItemId, 'ticket_id': item['kot_ticket_id'],
          'order_id': item['order_id'], 'order_item_id': item['order_item_id'], 'quantity_milli': quantityMilli,
          'kitchen_note': cleanNote, 'reason': cleanReason,
          'updated_at_utc_ms': now,
        }),
        'idempotency_key': 'kot-item-sync:$kotItemId:modified:$now',
        'status': 'pending', 'attempt_count': 0,
        'created_at_utc_ms': now, 'updated_at_utc_ms': now,
      });
      await txn.insert('audit_logs', {
        'id': _id(), 'actor_user_id': actor.user.id,
        'action': 'kot_item_modified', 'entity_type': 'kot_item',
        'entity_id': kotItemId,
        'details_json': jsonEncode({'old_quantity_milli': oldQuantity,
          'quantity_milli': quantityMilli, 'reason': cleanReason, 'kitchen_note': cleanNote}),
        'created_at_utc_ms': now,
      });
    });
  }

  Future<void> _recalculateKitchenState(
    Transaction txn, String ticketId, String orderId, int now,
  ) async {
    final itemRows = await txn.query('kot_items',
      columns: ['status'], where: 'kot_ticket_id = ?', whereArgs: [ticketId]);
    final states = itemRows.map((row) => row['status'] as String).toList();
    final ticketStatus = states.isNotEmpty && states.every((s) => s == 'cancelled')
        ? 'cancelled'
        : states.isNotEmpty && states.every((s) => s == 'served' || s == 'cancelled')
            ? 'served'
            : states.isNotEmpty && states.every((s) => s == 'ready' || s == 'served' || s == 'cancelled')
                ? 'ready'
                : states.any((s) => s == 'preparing') ? 'preparing' : 'queued';
    await txn.update('kot_tickets', {
      'status': ticketStatus, 'updated_at_utc_ms': now,
      if (ticketStatus == 'served' || ticketStatus == 'cancelled') 'completed_at_utc_ms': now,
    }, where: 'id = ?', whereArgs: [ticketId]);
    final ticketRows = await txn.query('kot_tickets',
      columns: ['status'], where: 'order_id = ?', whereArgs: [orderId]);
    final ticketStates = ticketRows.map((row) => row['status'] as String).toList();
    final orderStatus = ticketStates.isNotEmpty && ticketStates.every((s) => s == 'cancelled')
        ? 'cancelled'
        : ticketStates.isNotEmpty && ticketStates.every((s) => s == 'served' || s == 'cancelled')
            ? 'served'
            : ticketStates.isNotEmpty && ticketStates.every((s) => s == 'ready' || s == 'served' || s == 'cancelled')
                ? 'ready'
                : ticketStates.any((s) => s == 'preparing') ? 'preparing' : 'placed';
    await txn.update('orders', {'status': orderStatus, 'updated_at_utc_ms': now},
      where: 'id = ?', whereArgs: [orderId]);
  }

  Future<void> _requireOrderReadAccess(Transaction txn, AuthSession actor) async {
    await _requireActiveActor(txn, actor);
    if (!actor.isOwner && !actor.can(PosPermission.viewOrders)) {
      throw const AuthException('You do not have permission to view orders.');
    }
  }

  static const _orderFinancialFields = {
    'subtotal_paise', 'discount_paise', 'tax_paise', 'cgst_paise',
    'sgst_paise', 'igst_paise', 'service_charge_paise', 'total_paise',
    'paid_paise',
  };

  static const _itemFinancialFields = {
    'unit_price_paise', 'discount_paise', 'tax_rate_basis_points',
    'line_total_paise',
  };

  Future<List<Map<String, Object?>>> getOrders({
    required AuthSession actor,
    String? status,
  }) async {
    final db = await _database.database;
    return db.transaction((txn) async {
      await _requireOrderReadAccess(txn, actor);
      final filter = status == null ? '' : 'WHERE o.status = ?';
      final rows = await txn.rawQuery('''
        SELECT o.*, t.name AS table_name,
          COALESCE((SELECT SUM(p.amount_paise) FROM payments p
            WHERE p.order_id = o.id AND p.status = 'captured'), 0) AS paid_paise
        FROM orders o
        LEFT JOIN dining_tables t ON t.id = o.table_id
        $filter
        ORDER BY o.created_at_utc_ms DESC
      ''', status == null ? [] : [status]);
      if (actor.isOwner || actor.can(PosPermission.viewBillAmounts)) return rows;
      return rows.map((row) => Map<String, Object?>.from(row)
        ..removeWhere((key, _) => _orderFinancialFields.contains(key))).toList();
    });
  }

  Future<List<Map<String, Object?>>> getOrderItems(
    String orderId, {required AuthSession actor}
  ) async {
    final db = await _database.database;
    return db.transaction((txn) async {
      await _requireOrderReadAccess(txn, actor);
      final rows = await txn.query('order_items', where: 'order_id = ?',
        whereArgs: [orderId], orderBy: 'created_at_utc_ms ASC');
      final result = <Map<String, Object?>>[];
      for (final row in rows) {
        final modifiers = await txn.query('order_item_modifiers',
          where: 'order_item_id = ?', whereArgs: [row['id']],
          orderBy: 'created_at_utc_ms ASC, id ASC');
        final safeRow = Map<String, Object?>.from(row);
        final safeModifiers = modifiers.map(Map<String, Object?>.from).toList();
        if (!actor.isOwner && !actor.can(PosPermission.viewBillAmounts)) {
          safeRow.removeWhere((key, _) => _itemFinancialFields.contains(key));
          for (final modifier in safeModifiers) {
            modifier.remove('unit_price_delta_paise');
          }
        }
        result.add({...safeRow, 'modifiers': safeModifiers});
      }
      return result;
    });
  }

  Future<void> _requireBillReadPermission(AuthSession actor) async {
    if (!actor.can(PosPermission.viewBillAmounts) &&
        !actor.can(PosPermission.collectPayments)) {
      throw const AuthException('You do not have permission to view payment details.');
    }
    final db = await _database.database;
    final users = await db.query('users', columns: ['is_active'],
      where: 'id = ?', whereArgs: [actor.user.id], limit: 1);
    if (users.isEmpty || users.single['is_active'] != 1) {
      throw const AuthException('Your account is inactive. Sign in again.');
    }
  }

  Future<List<Map<String, Object?>>> getOrderPayments(
    String orderId, {required AuthSession actor}
  ) async {
    await _requireBillReadPermission(actor);
    return (await _database.database).query('payments', where: 'order_id = ?',
      whereArgs: [orderId], orderBy: 'created_at_utc_ms ASC');
  }


  /// Records a full refund of every captured payment. No gateway reversal is initiated.
  Future<int> refundOrder({
    required AuthSession actor,
    required String orderId,
    required String reason,
  }) async {
    final cleanReason = reason.trim();
    if (cleanReason.isEmpty) throw ArgumentError('A refund reason is required.');
    if (!['owner', 'manager'].contains(actor.user.role)) {
      throw const AuthException('Only the owner or a manager can process refunds.');
    }
    final db = await _database.database;
    return db.transaction((txn) async {
      await _requireActiveActor(txn, actor);
      final rows = await txn.query('orders', where: 'id = ?', whereArgs: [orderId], limit: 1);
      if (rows.isEmpty) throw StateError('Order not found.');
      final order = rows.single;
      if (order['payment_status'] == 'refunded') {
        final prior = await txn.rawQuery(
          'SELECT COALESCE(SUM(amount_paise), 0) AS total FROM refunds WHERE order_id = ?',
          [orderId]);
        return prior.single['total'] as int;
      }
      if (order['payment_status'] != 'paid') {
        throw StateError('Only fully paid orders can be refunded. Partial refunds are not supported.');
      }
      final captured = await txn.query('payments',
        where: "order_id = ? AND status = 'captured'",
        whereArgs: [orderId], orderBy: 'created_at_utc_ms ASC');
      if (captured.isEmpty) throw StateError('No captured payments are available to refund.');
      final now = _now();
      var total = 0;
      for (final payment in captured) {
        final paymentId = payment['id'] as String;
        final amount = payment['amount_paise'] as int;
        final refundId = _id();
        final key = 'refund:$paymentId';
        await txn.insert('refunds', {
          'id': refundId, 'payment_id': paymentId, 'order_id': orderId,
          'amount_paise': amount, 'reason': cleanReason,
          'idempotency_key': key, 'created_by_user_id': actor.user.id,
          'created_at_utc_ms': now,
        });
        await txn.update('payments', {'status': 'refunded'},
          where: "id = ? AND status = 'captured'", whereArgs: [paymentId]);
        await txn.insert('sync_queue', {
          'id': _id(), 'entity_type': 'refund', 'entity_id': refundId,
          'operation': 'upsert',
          'payload_json': jsonEncode({'id': refundId, 'payment_id': paymentId,
            'order_id': orderId, 'amount_paise': amount, 'reason': cleanReason,
            'created_at_utc_ms': now}),
          'idempotency_key': key, 'status': 'pending', 'attempt_count': 0,
          'created_at_utc_ms': now, 'updated_at_utc_ms': now,
        });
        total += amount;
      }
      await txn.update('orders', {'payment_status': 'refunded', 'updated_at_utc_ms': now},
        where: 'id = ?', whereArgs: [orderId]);
      await txn.insert('audit_logs', {
        'id': _id(), 'actor_user_id': actor.user.id, 'action': 'order_refunded',
        'entity_type': 'order', 'entity_id': orderId,
        'details_json': jsonEncode({'amount_paise': total, 'reason': cleanReason,
          'payment_count': captured.length}),
        'created_at_utc_ms': now,
      });
      await txn.insert('sync_queue', {
        'id': _id(), 'entity_type': 'order', 'entity_id': orderId, 'operation': 'upsert',
        'payload_json': jsonEncode({'id': orderId, 'payment_status': 'refunded',
          'updated_at_utc_ms': now}),
        'idempotency_key': 'order:$orderId:refunded', 'status': 'pending',
        'attempt_count': 0, 'created_at_utc_ms': now + 1, 'updated_at_utc_ms': now,
      });
      return total;
    });
  }

  /// Saves the server-confirmed refund state locally. Pending amounts remain
  /// reserved so a second request cannot exceed the captured payment balance.
  Future<void> recordRazorpayRefund({
    required AuthSession actor,
    required String paymentId,
    required int amountPaise,
    required String reason,
    required String idempotencyKey,
    required String status,
    String? providerRefundId,
  }) async {
    if (!['owner', 'manager'].contains(actor.user.role)) {
      throw const AuthException('Only the owner or a manager can process refunds.');
    }
    if (amountPaise < 100 || reason.trim().isEmpty ||
        !['pending', 'processed', 'failed'].contains(status)) {
      throw ArgumentError('Invalid Razorpay refund details.');
    }
    final db = await _database.database;
    await db.transaction((txn) async {
      await _requireActiveActor(txn, actor);
      final payments = await txn.query('payments', where: 'id = ?', whereArgs: [paymentId], limit: 1);
      if (payments.isEmpty) throw StateError('Payment not found.');
      final payment = payments.single;
      if (payment['payment_provider'] != 'razorpay' ||
          payment['provider_intent_id'] is! String ||
          (payment['status'] != 'captured' && payment['status'] != 'refunded')) {
        throw StateError('This payment is not eligible for a Razorpay refund.');
      }
      final prior = await txn.query('payment_refund_records',
        where: 'idempotency_key = ?', whereArgs: [idempotencyKey], limit: 1);
      final now = _now();
      if (prior.isNotEmpty) {
        final saved = prior.single;
        if (saved['payment_id'] != paymentId || saved['amount_paise'] != amountPaise ||
            saved['reason'] != reason.trim()) {
          throw StateError('Refund idempotency key was reused with different details.');
        }
        // Webhook delivery can be duplicated or out of order. Never let a
        // stale pending/failed response downgrade an already terminal result.
        if (['processed', 'failed'].contains(saved['status']) && saved['status'] != status) {
          return;
        }
        await txn.update('payment_refund_records', {
          'status': status,
          if (providerRefundId != null) 'provider_refund_id': providerRefundId,
          'updated_at_utc_ms': now,
        }, where: 'id = ?', whereArgs: [saved['id']]);
      } else {
        final totals = await txn.rawQuery(
          "SELECT COALESCE(SUM(amount_paise),0) AS n FROM payment_refund_records WHERE payment_id = ? AND status IN ('pending','processed')",
          [paymentId]);
        final reserved = totals.single['n'] as int;
        if (amountPaise > (payment['amount_paise'] as int) - reserved) {
          throw StateError('Refund exceeds the remaining captured payment balance.');
        }
        await txn.insert('payment_refund_records', {
          'id': _id(), 'payment_id': paymentId, 'order_id': payment['order_id'],
          'provider_refund_id': providerRefundId, 'amount_paise': amountPaise,
          'reason': reason.trim(), 'idempotency_key': idempotencyKey,
          'status': status, 'created_by_user_id': actor.user.id,
          'created_at_utc_ms': now, 'updated_at_utc_ms': now,
        });
      }
      final processed = await txn.rawQuery(
        "SELECT COALESCE(SUM(amount_paise),0) AS n FROM payment_refund_records WHERE payment_id = ? AND status = 'processed'",
        [paymentId]);
      if ((processed.single['n'] as int) >= (payment['amount_paise'] as int)) {
        await txn.update('payments', {'status': 'refunded'},
          where: 'id = ?', whereArgs: [paymentId]);
      }
      final orderPayments = await txn.rawQuery(
        "SELECT COALESCE(SUM(amount_paise),0) AS n FROM payments WHERE order_id = ? AND status IN ('captured','refunded')",
        [payment['order_id']]);
      final orderRefunds = await txn.rawQuery(
        "SELECT COALESCE(SUM(amount_paise),0) AS n FROM payment_refund_records WHERE order_id = ? AND status = 'processed'",
        [payment['order_id']]);
      if ((orderPayments.single['n'] as int) > 0 &&
          (orderRefunds.single['n'] as int) >= (orderPayments.single['n'] as int)) {
        await txn.update('orders', {'payment_status': 'refunded', 'updated_at_utc_ms': now},
          where: 'id = ?', whereArgs: [payment['order_id']]);
      }
      await txn.insert('sync_queue', {
        'id': _id(), 'entity_type': 'payment_refund', 'entity_id': paymentId,
        'operation': 'upsert',
        'payload_json': jsonEncode({
          'payment_id': paymentId, 'order_id': payment['order_id'],
          'provider_refund_id': providerRefundId, 'amount_paise': amountPaise,
          'reason': reason.trim(), 'idempotency_key': idempotencyKey,
          'status': status, 'updated_at_utc_ms': now,
        }),
        'idempotency_key': 'payment-refund:$idempotencyKey',
        'status': 'pending', 'attempt_count': 0,
        'created_at_utc_ms': now, 'updated_at_utc_ms': now,
      }, conflictAlgorithm: ConflictAlgorithm.ignore);
      await txn.insert('audit_logs', {
        'id': _id(), 'actor_user_id': actor.user.id,
        'action': 'razorpay_refund_$status', 'entity_type': 'payment',
        'entity_id': paymentId,
        'details_json': jsonEncode({'amount_paise': amountPaise, 'reason': reason.trim(),
          'provider_refund_id': providerRefundId, 'idempotency_key': idempotencyKey}),
        'created_at_utc_ms': now,
      });
    });
  }

  Future<List<Map<String, Object?>>> getPaymentRefundRecords(
    String orderId, {required AuthSession actor}
  ) async {
    await _requireBillReadPermission(actor);
    return (await _database.database).query('payment_refund_records',
      where: 'order_id = ?', whereArgs: [orderId],
      orderBy: 'created_at_utc_ms ASC');
  }

  Future<List<Map<String, Object?>>> getOrderRefunds(
    String orderId, {required AuthSession actor}
  ) async {
    await _requireBillReadPermission(actor);
    return (await _database.database).query('refunds',
      where: 'order_id = ?', whereArgs: [orderId],
      orderBy: 'created_at_utc_ms ASC');
  }

  /// Completes only paid orders that have reached the appropriate kitchen state.
  /// Dine-in orders must be served; takeaway/delivery may complete when ready.
  Future<void> completeOrder({required AuthSession actor, required String orderId}) async {
    if (!actor.can(PosPermission.completeOrders)) {
      throw const AuthException('You do not have permission to complete orders.');
    }
    final db = await _database.database;
    await db.transaction((txn) async {
      await _requireActiveActor(txn, actor);
      final rows = await txn.query('orders', where: 'id = ?', whereArgs: [orderId], limit: 1);
      if (rows.isEmpty) throw StateError('Order not found.');
      final order = rows.single;
      final status = order['status'] as String;
      if (status == 'completed') return;
      if (status == 'cancelled') throw StateError('Cancelled orders cannot be completed.');
      if (order['payment_status'] != 'paid') {
        throw StateError('The order must be fully paid before completion.');
      }
      final requiredKitchenStatus = order['order_type'] == 'dine_in' ? 'served' : 'ready';
      final allowed = requiredKitchenStatus == 'served'
          ? status == 'served'
          : status == 'ready' || status == 'served';
      if (!allowed) throw StateError('The order must reach $requiredKitchenStatus before completion.');
      final now = _now();
      await txn.update('orders', {'status': 'completed', 'updated_at_utc_ms': now},
        where: 'id = ?', whereArgs: [orderId]);
      await txn.insert('sync_queue', {
        'id': _id(), 'entity_type': 'order', 'entity_id': orderId, 'operation': 'upsert',
        'payload_json': jsonEncode({'id': orderId, 'status': 'completed', 'updated_at_utc_ms': now}),
        'idempotency_key': 'order:$orderId:completed', 'status': 'pending',
        'attempt_count': 0, 'created_at_utc_ms': now, 'updated_at_utc_ms': now,
      });
      await txn.insert('audit_logs', {
        'id': _id(), 'actor_user_id': actor.user.id, 'action': 'order_completed',
        'entity_type': 'order', 'entity_id': orderId,
        'details_json': jsonEncode({'previous_status': status}), 'created_at_utc_ms': now,
      });
    });
  }

  /// Cancellation is allowed only before payment and before food is served.
  /// Paid/part-paid orders require a separate refund workflow, not cancellation.
  Future<void> cancelOrder({required AuthSession actor, required String orderId}) async {
    if (!actor.can(PosPermission.takeOrders)) {
      throw const AuthException('You do not have permission to cancel orders.');
    }
    final db = await _database.database;
    await db.transaction((txn) async {
      await _requireActiveActor(txn, actor);
      final rows = await txn.query('orders', where: 'id = ?', whereArgs: [orderId], limit: 1);
      if (rows.isEmpty) throw StateError('Order not found.');
      final order = rows.single;
      final status = order['status'] as String;
      if (status == 'cancelled') return;
      if (status == 'completed') throw StateError('Completed orders cannot be cancelled.');
      if (order['payment_status'] != 'unpaid') {
        throw StateError('Paid or partially paid orders cannot be cancelled. Process a refund first.');
      }
      if (status == 'served') throw StateError('Served orders cannot be cancelled.');
      final now = _now();
      // Restore inventory only for an unpaid cancellation; unique movement keys
      // make repeated cancellation calls unable to add stock twice.
      final saleMovements = await txn.query('stock_movements',
        where: "reference_id = ? AND movement_type = 'sale'", whereArgs: [orderId]);
      for (final movement in saleMovements) {
        final itemId = movement['menu_item_id'] as String;
        final sold = -(movement['quantity_delta_milli'] as int);
        final restoreKey = 'sale-void:$orderId:$itemId';
        final alreadyRestored = await txn.query('stock_movements',
          columns: ['id'], where: 'idempotency_key = ?', whereArgs: [restoreKey], limit: 1);
        if (alreadyRestored.isNotEmpty) continue;
        final itemRows = await txn.query('menu_items',
          columns: ['stock_quantity_milli', 'sku'], where: 'id = ?', whereArgs: [itemId], limit: 1);
        if (itemRows.isEmpty) throw StateError('Tracked menu item missing during stock restoration.');
        final after = (itemRows.single['stock_quantity_milli'] as int) + sold;
        await txn.update('menu_items', {'stock_quantity_milli': after, 'updated_at_utc_ms': now},
          where: 'id = ?', whereArgs: [itemId]);
        await txn.insert('stock_movements', {
          'id': _id(), 'menu_item_id': itemId, 'movement_type': 'sale_void',
          'quantity_delta_milli': sold, 'stock_after_milli': after,
          'reference_id': orderId, 'idempotency_key': restoreKey,
          'reason': 'Cancelled order $orderId', 'actor_user_id': actor.user.id,
          'created_at_utc_ms': now,
        });
        await txn.insert('sync_queue', {
          'id': _id(), 'entity_type': 'stock_movement', 'entity_id': restoreKey,
          'operation': 'upsert',
          'payload_json': jsonEncode({'sku': itemRows.single['sku'], 'movement_type': 'sale_void',
            'quantity_delta_milli': sold, 'stock_after_milli': after,
            'reference_id': orderId, 'idempotency_key': restoreKey,
            'reason': 'Cancelled order $orderId', 'created_at_utc_ms': now}),
          'idempotency_key': 'stock:$restoreKey', 'status': 'pending',
          'attempt_count': 0, 'created_at_utc_ms': now + 1, 'updated_at_utc_ms': now,
        });
      }
      final ingredientSales = await txn.query('ingredient_movements',
        where: "reference_id = ? AND movement_type = 'recipe_sale'", whereArgs: [orderId]);
      for (final movement in ingredientSales) {
        final ingredientId = movement['ingredient_id'] as String;
        final restoreKey = 'recipe-sale-void:$orderId:$ingredientId';
        final prior = await txn.query('ingredient_movements', columns: ['id'],
          where: 'idempotency_key = ?', whereArgs: [restoreKey], limit: 1);
        if (prior.isNotEmpty) continue;
        final quantity = -(movement['quantity_delta_milli'] as int);
        final ingredientRows = await txn.query('ingredients',
          columns: ['stock_quantity_milli'], where: 'id = ?', whereArgs: [ingredientId], limit: 1);
        if (ingredientRows.isEmpty) throw StateError('Recipe ingredient missing during stock restoration.');
        final after = (ingredientRows.single['stock_quantity_milli'] as int) + quantity;
        await txn.update('ingredients', {'stock_quantity_milli': after, 'updated_at_utc_ms': now},
          where: 'id = ?', whereArgs: [ingredientId]);
        await txn.insert('ingredient_movements', {
          'id': _id(), 'ingredient_id': ingredientId, 'movement_type': 'recipe_sale_void',
          'quantity_delta_milli': quantity, 'stock_after_milli': after,
          'reference_id': orderId, 'idempotency_key': restoreKey,
          'reason': 'Cancelled order $orderId', 'actor_user_id': actor.user.id,
          'created_at_utc_ms': now,
        });
        await txn.insert('sync_queue', {
          'id': _id(), 'entity_type': 'ingredient_movement', 'entity_id': restoreKey,
          'operation': 'upsert',
          'payload_json': jsonEncode({
            'ingredient_id': ingredientId, 'movement_type': 'recipe_sale_void',
            'quantity_delta_milli': quantity, 'stock_after_milli': after,
            'reference_id': orderId, 'idempotency_key': restoreKey,
            'reason': 'Cancelled order $orderId', 'created_at_utc_ms': now,
          }),
          'idempotency_key': 'ingredient:$restoreKey', 'status': 'pending',
          'attempt_count': 0, 'created_at_utc_ms': now + 1, 'updated_at_utc_ms': now,
        });
      }
      await txn.update('orders', {'status': 'cancelled', 'updated_at_utc_ms': now},
        where: 'id = ?', whereArgs: [orderId]);
      final tickets = await txn.query('kot_tickets', columns: ['id'],
        where: 'order_id = ? AND status != ?', whereArgs: [orderId, 'cancelled']);
      for (final ticket in tickets) {
        final ticketId = ticket['id'] as String;
        await txn.update('kot_tickets', {'status': 'cancelled', 'updated_at_utc_ms': now},
          where: 'id = ?', whereArgs: [ticketId]);
        await txn.update('kot_items', {'status': 'cancelled'},
          where: 'kot_ticket_id = ?', whereArgs: [ticketId]);
        await txn.insert('sync_queue', {
          'id': _id(), 'entity_type': 'kot_ticket', 'entity_id': ticketId, 'operation': 'upsert',
          'payload_json': jsonEncode({'id': ticketId, 'order_id': orderId,
            'status': 'cancelled', 'updated_at_utc_ms': now}),
          'idempotency_key': 'kot:$ticketId:cancelled', 'status': 'pending',
          'attempt_count': 0, 'created_at_utc_ms': now, 'updated_at_utc_ms': now,
        });
      }
      await txn.insert('sync_queue', {
        'id': _id(), 'entity_type': 'order', 'entity_id': orderId, 'operation': 'upsert',
        'payload_json': jsonEncode({'id': orderId, 'status': 'cancelled', 'updated_at_utc_ms': now}),
        'idempotency_key': 'order:$orderId:cancelled', 'status': 'pending',
        'attempt_count': 0, 'created_at_utc_ms': now, 'updated_at_utc_ms': now,
      });
      await txn.insert('audit_logs', {
        'id': _id(), 'actor_user_id': actor.user.id, 'action': 'order_cancelled',
        'entity_type': 'order', 'entity_id': orderId,
        'details_json': jsonEncode({'previous_status': status}), 'created_at_utc_ms': now,
      });
    });
  }
}
