import 'dart:convert';
import 'dart:math';

import 'package:sqflite/sqflite.dart';

import 'app_database.dart';

/// Applies durable inbox events to the master's business tables.
///
/// Order, payment, kitchen-ticket, and supported stock updates are applied
/// transactionally. Unsupported or unsafe event types are rejected explicitly.
class SyncDependencyPending implements Exception {
  const SyncDependencyPending(this.message);
  final String message;
}

class SyncInboxProcessor {
  SyncInboxProcessor(this._database);

  final AppDatabase _database;

  static String _id() {
    final random = Random.secure();
    return List.generate(32, (_) => random.nextInt(16).toRadixString(16)).join();
  }

  Future<Map<String, Object?>> _orderForSource(
    Transaction txn,
    String orderId,
    String sourceDeviceId, {
    bool cloudSource = false,
  }) async {
    final rows = await txn.query('orders',
      where: 'id = ?', whereArgs: [orderId], limit: 1);
    if (rows.isEmpty) {
      throw SyncDependencyPending('Waiting for source order $orderId to synchronize.');
    }
    if (!cloudSource && rows.single['device_id'] != sourceDeviceId) {
      throw StateError('Order $orderId belongs to a different terminal.');
    }
    return rows.single;
  }

  Future<InboxProcessResult> processReceived({int limit = 500}) async {
    if (limit < 1 || limit > 500) {
      throw ArgumentError.value(limit, 'limit', 'Must be between 1 and 500.');
    }
    final db = await _database.database;
    var processed = 0;
    var rejected = 0;

    // Revisit deferred events while each pass makes progress. This allows
    // dependent events received before their order/payment to apply in the
    // same processing cycle, without permanently rejecting valid events.
    while (true) {
      final rows = await db.query(
        'sync_inbox',
        where: "status = 'received'",
        orderBy: 'received_at_utc_ms ASC, id ASC',
        limit: limit,
      );
      if (rows.isEmpty) break;
      var madeProgress = false;

      for (final row in rows) {
        var applied = false;
        try {
          await db.transaction((txn) async {
            final current = await txn.query('sync_inbox',
              where: "id = ? AND status = 'received'",
              whereArgs: [row['id']], limit: 1);
            if (current.isEmpty) return;
            final event = current.single;
            final decoded = jsonDecode(event['payload_json'] as String);
            if (decoded is! Map<String, dynamic>) {
              throw const FormatException('Sync payload must be a JSON object.');
            }
            if (event['operation'] == 'delete') {
              await _applyDelete(txn, event, decoded);
            } else if (event['operation'] == 'command') {
              // Commands require an explicit, versioned command handler. Never
              // acknowledge an unknown command as if it changed local state.
              throw const FormatException('Unsupported cloud command. No command handler is registered.');
            } else if (event['operation'] == 'upsert') {
              switch (event['entity_type']) {
              case 'menu_category':
                await _applyMenuCategory(txn, event, decoded);
                break;
              case 'menu_item':
                await _applyMenuItem(txn, event, decoded);
                break;
              case 'dining_table_section':
                await _applyDiningTableSection(txn, event, decoded);
                break;
              case 'dining_table':
                await _applyDiningTable(txn, event, decoded);
                break;
              case 'dining_table_reservation':
                await _applyDiningTableReservation(txn, event, decoded);
                break;
              case 'order':
                await _applyOrder(txn, event, decoded);
                break;
              case 'split_bill':
                await _applySplitBill(txn, event, decoded);
                break;
              case 'payment':
                await _applyPayment(txn, event, decoded);
                break;
              case 'receipt_print':
                await _applyReceiptPrint(txn, event, decoded);
                break;
              case 'refund':
                await _applyRefund(txn, event, decoded);
                break;
              case 'kiosk_order_token':
                await _applyKioskOrderToken(txn, event, decoded);
                break;
              case 'kot_ticket':
                await _applyKotStatus(txn, event, decoded);
                break;
              case 'kitchen_station':
                await _applyKitchenStation(txn, event, decoded);
                break;
              case 'menu_item_kitchen_station':
                await _applyMenuItemKitchenStation(txn, event, decoded);
                break;
              case 'kot_item_status':
              case 'kot_item_cancelled':
              case 'kot_item_modified':
                await _applyKotItemEvent(txn, event, decoded);
                break;
              case 'stock_movement':
                await _applyStockMovement(txn, event, decoded);
                break;
              case 'ingredient_movement':
                await _applyIngredientMovement(txn, event, decoded);
                break;
              case 'menu_option_group':
                await _applyMenuOptionGroup(txn, event, decoded);
                break;
              case 'menu_item_option':
                await _applyMenuItemOption(txn, event, decoded);
                break;
              case 'menu_customization':
                await _applyMenuCustomization(txn, event, decoded);
                break;
              case 'supplier':
                await _applySupplier(txn, event, decoded);
                break;
              case 'purchase':
                if (!await _applyPurchase(txn, event, decoded)) {
                  throw const SyncDependencyPending('Waiting for the source supplier before applying its purchase.');
                }
                break;
              default:
                throw const FormatException('Unsupported sync event type.');
              }
            } else {
              throw const FormatException('Unsupported sync operation.');
            }
            await txn.update('sync_inbox', {
              'status': 'processed',
              'processed_at_utc_ms': DateTime.now().toUtc().millisecondsSinceEpoch,
              'last_error': null,
            }, where: 'id = ?', whereArgs: [event['id']]);
            applied = true;
          });
          if (applied) {
            processed++;
            madeProgress = true;
          }
        } on SyncDependencyPending catch (error) {
          // Keep the receipt in 'received'. Persist the dependency reason so
          // operators and tests can distinguish a missing parent from a
          // malformed event without permanently rejecting a valid retry.
          await db.update('sync_inbox', {
            'last_error': error.message,
          }, where: "id = ? AND status = 'received'", whereArgs: [row['id']]);
        } on FormatException catch (error) {
          await _reject(db, row['id'] as String, error.message);
          rejected++;
          madeProgress = true;
        } on ArgumentError catch (error) {
          await _reject(db, row['id'] as String, error.message);
          rejected++;
          madeProgress = true;
        } on StateError catch (error) {
          await _reject(db, row['id'] as String, error.message);
          rejected++;
          madeProgress = true;
        }
      }

      // All remaining receipts are waiting for dependencies not in the inbox.
      if (!madeProgress) break;
    }
    return InboxProcessResult(processed: processed, rejected: rejected);
  }

  Future<void> _applyMenuCategory(
    Transaction txn, Map<String, Object?> event, Map<String, dynamic> payload,
  ) async {
    final id = payload['id'];
    final name = payload['name'];
    final sortOrder = payload['sort_order'] ?? 0;
    final active = payload['is_active'] ?? true;
    if (id is! String || id.isEmpty || id != event['entity_id'] ||
        name is! String || name.trim().isEmpty || name.length > 80 ||
        sortOrder is! int || active is! bool) {
      throw const FormatException('Menu category sync payload is invalid.');
    }
    final duplicate = await txn.query('categories', columns: ['id'],
      where: 'name = ? COLLATE NOCASE AND id != ?',
      whereArgs: [name.trim(), id], limit: 1);
    if (duplicate.isNotEmpty) {
      throw StateError('Menu category name conflicts with a different local category ID.');
    }
    final now = DateTime.now().toUtc().millisecondsSinceEpoch;
    final existing = await txn.query('categories', where: 'id = ?', whereArgs: [id], limit: 1);
    final values = <String, Object?>{
      'name': name.trim(), 'sort_order': sortOrder,
      'is_active': active ? 1 : 0, 'updated_at_utc_ms': now,
    };
    if (existing.isEmpty) {
      await txn.insert('categories', {
        'id': id, ...values, 'created_at_utc_ms': now,
      });
    } else {
      await txn.update('categories', values, where: 'id = ?', whereArgs: [id]);
    }
  }

  Future<void> _applyMenuItem(
    Transaction txn, Map<String, Object?> event, Map<String, dynamic> payload,
  ) async {
    final id = payload['id'];
    final name = payload['name'];
    final price = payload['price_paise'];
    final tax = payload['tax_rate_basis_points'] ?? 0;
    final sortOrder = payload['sort_order'] ?? 0;
    final available = payload['is_available'] ?? true;
    final vegetarian = payload['is_vegetarian'] ?? false;
    final categoryId = payload['category_id'];
    if (id is! String || id.isEmpty || id != event['entity_id'] ||
        name is! String || name.trim().isEmpty || name.length > 120 ||
        price is! int || price < 0 || price > 100000000 ||
        tax is! int || tax < 0 || tax > 10000 ||
        sortOrder is! int || available is! bool || vegetarian is! bool ||
        (categoryId != null && categoryId is! String)) {
      throw const FormatException('Menu item sync payload is invalid.');
    }
    if (categoryId is String) {
      final category = await txn.query('categories', columns: ['id'],
        where: 'id = ?', whereArgs: [categoryId], limit: 1);
      if (category.isEmpty) {
        throw const SyncDependencyPending('Waiting for the menu category before applying its menu item.');
      }
    }
    final sku = payload['sku'];
    final description = payload['description'];
    if (sku != null && (sku is! String || sku.trim().isEmpty || sku.length > 64)) {
      throw const FormatException('Menu item SKU is invalid.');
    }
    if (description != null && description is! String) {
      throw const FormatException('Menu item description is invalid.');
    }
    if (sku is String) {
      final duplicateSku = await txn.query('menu_items', columns: ['id'],
        where: 'UPPER(sku) = ? AND id != ?', whereArgs: [sku.trim().toUpperCase(), id], limit: 1);
      if (duplicateSku.isNotEmpty) {
        throw StateError('Menu item SKU conflicts with a different local menu item ID.');
      }
    }
    final now = DateTime.now().toUtc().millisecondsSinceEpoch;
    final existing = await txn.query('menu_items', where: 'id = ?', whereArgs: [id], limit: 1);
    final values = <String, Object?>{
      'category_id': categoryId,
      'name': name.trim(),
      'description': description,
      'sku': sku is String ? sku.trim().toUpperCase() : null,
      'price_paise': price,
      'tax_rate_basis_points': tax,
      'is_vegetarian': vegetarian ? 1 : 0,
      'is_available': available ? 1 : 0,
      'sort_order': sortOrder,
      'needs_review': payload['needs_review'] == true ? 1 : 0,
      'updated_at_utc_ms': now,
    };
    if (existing.isEmpty) {
      await txn.insert('menu_items', {
        'id': id, ...values, 'created_at_utc_ms': now,
        'source_page': payload['source_page'],
      });
    } else {
      await txn.update('menu_items', values, where: 'id = ?', whereArgs: [id]);
    }
  }

  Future<void> _applyDiningTableSection(Transaction txn, Map<String, Object?> event, Map<String, dynamic> payload) async {
    final id = payload['id'];
    final name = payload['name'];
    if (id is! String || id.isEmpty || id != event['entity_id'] ||
        name is! String || name.trim().isEmpty || name.length > 80) {
      throw const FormatException('Dining table section sync payload is invalid.');
    }
    final now = DateTime.now().toUtc().millisecondsSinceEpoch;
    final active = payload['is_active'] == false ? 0 : 1;
    final existing = await txn.query('dining_table_sections', where: 'id = ?', whereArgs: [id], limit: 1);
    final conflict = await txn.query('dining_table_sections', columns: ['id'],
      where: 'name = ? COLLATE NOCASE AND id != ?', whereArgs: [name.trim(), id], limit: 1);
    if (conflict.isNotEmpty) throw StateError('Dining floor name conflicts with another master floor.');
    if (existing.isEmpty) {
      await txn.insert('dining_table_sections', {'id': id, 'name': name.trim(),
        'sort_order': payload['sort_order'] is int ? payload['sort_order'] : 0,
        'is_active': active, 'created_at_utc_ms': payload['created_at_utc_ms'] is int ? payload['created_at_utc_ms'] : now,
        'updated_at_utc_ms': payload['updated_at_utc_ms'] is int ? payload['updated_at_utc_ms'] : now});
    } else {
      await txn.update('dining_table_sections', {'name': name.trim(), 'is_active': active,
        'updated_at_utc_ms': payload['updated_at_utc_ms'] is int ? payload['updated_at_utc_ms'] : now},
        where: 'id = ?', whereArgs: [id]);
    }
  }

  Future<void> _applyDiningTable(Transaction txn, Map<String, Object?> event, Map<String, dynamic> payload) async {
    final id = payload['id'];
    if (id is! String || id.isEmpty || id != event['entity_id']) {
      throw const FormatException('Dining table sync identity is invalid.');
    }
    final existing = await txn.query('dining_tables', where: 'id = ?', whereArgs: [id], limit: 1);
    final old = existing.isEmpty ? <String, Object?>{} : existing.single;
    final name = payload['name'] ?? old['name'];
    final capacity = payload['capacity'] ?? old['capacity'];
    if (name is! String || name.trim().isEmpty || capacity is! int || capacity < 1 || capacity > 50) {
      throw const FormatException('Dining table sync payload is incomplete.');
    }
    final sectionId = payload.containsKey('section_id') ? payload['section_id'] : old['section_id'];
    if (sectionId is String) {
      final section = await txn.query('dining_table_sections', columns: ['id'], where: 'id = ?', whereArgs: [sectionId], limit: 1);
      if (section.isEmpty) throw const SyncDependencyPending('Waiting for the dining floor before applying its table.');
    }
    final serverId = payload.containsKey('assigned_server_user_id') ? payload['assigned_server_user_id'] : old['assigned_server_user_id'];
    if (serverId is String) {
      final server = await txn.rawQuery("""
        SELECT u.id FROM users u LEFT JOIN staff_role_overrides r ON r.user_id = u.id
        WHERE u.id = ? AND u.is_active = 1 AND (u.role = 'server' OR r.role = 'server')
      """, [serverId]);
      if (server.isEmpty) throw const SyncDependencyPending('Waiting for the assigned active server account before applying its table.');
    }
    final shape = payload['shape'] ?? old['shape'] ?? 'rectangle';
    final positionX = payload['position_x'] ?? old['position_x'] ?? 0.0;
    final positionY = payload['position_y'] ?? old['position_y'] ?? 0.0;
    if (shape is! String || !['rectangle', 'round', 'square'].contains(shape) ||
        positionX is! num || !positionX.isFinite || positionX < 0 || positionX > 1 ||
        positionY is! num || !positionY.isFinite || positionY < 0 || positionY > 1) {
      throw const FormatException('Dining table floor-plan metadata is invalid.');
    }
    final status = payload['operational_status'] ?? old['operational_status'] ?? 'ready';
    if (status is! String || !['ready', 'cleaning', 'blocked'].contains(status)) {
      throw const FormatException('Dining table operational status is invalid.');
    }
    final values = <String, Object?>{
      'name': name.trim(), 'capacity': capacity,
      'is_active': payload['is_active'] == false ? 0 : (payload['is_active'] == true ? 1 : (old['is_active'] ?? 1)),
      'section_id': sectionId, 'operational_status': status,
      'shape': shape,
      'position_x': positionX.toDouble(),
      'position_y': positionY.toDouble(),
      'assigned_server_user_id': serverId,
      // Insert/update the table before linking the group to respect the FK.
      'merge_group_id': null,
    };
    if (existing.isEmpty) {
      await txn.insert('dining_tables', {'id': id, ...values, 'sort_order': 0});
    } else {
      await txn.update('dining_tables', values, where: 'id = ?', whereArgs: [id]);
    }

    final previousGroupId = old['merge_group_id'] as String?;
    final groupId = payload['merge_group_id'];
    if (groupId != null) {
      if (groupId is! String || groupId.isEmpty) {
        throw const FormatException('Merged table group identity is invalid.');
      }
      final primaryId = payload['primary_table_id'];
      if (primaryId is! String || primaryId.isEmpty) {
        throw const FormatException('Merged table event is missing its primary table.');
      }
      final primary = await txn.query('dining_tables', columns: ['id'],
        where: 'id = ?', whereArgs: [primaryId], limit: 1);
      if (primary.isEmpty) {
        throw const SyncDependencyPending('Waiting for the primary merged table before applying its group.');
      }
      final group = await txn.query('dining_table_groups', where: 'id = ?', whereArgs: [groupId], limit: 1);
      final now = DateTime.now().toUtc().millisecondsSinceEpoch;
      if (group.isEmpty) {
        await txn.insert('dining_table_groups', {'id': groupId, 'primary_table_id': primaryId,
          'name': null, 'created_by_user_id': null, 'created_at_utc_ms': now, 'updated_at_utc_ms': now});
      } else {
        await txn.update('dining_table_groups', {'primary_table_id': primaryId, 'updated_at_utc_ms': now},
          where: 'id = ?', whereArgs: [groupId]);
      }
      await txn.update('dining_tables', {'merge_group_id': groupId},
        where: 'id = ?', whereArgs: [id]);
    } else if (previousGroupId != null) {
      final remaining = await txn.query('dining_tables', columns: ['id'],
        where: 'merge_group_id = ?', whereArgs: [previousGroupId], limit: 1);
      if (remaining.isEmpty) {
        await txn.delete('dining_table_groups', where: 'id = ?', whereArgs: [previousGroupId]);
      }
    }
  }

  Future<void> _applyDiningTableReservation(Transaction txn, Map<String, Object?> event, Map<String, dynamic> payload) async {
    final id = payload['id'];
    if (id is! String || id.isEmpty || id != event['entity_id']) {
      throw const FormatException('Dining table reservation sync identity is invalid.');
    }
    final existing = await txn.query('dining_table_reservations', where: 'id = ?', whereArgs: [id], limit: 1);
    final status = payload['status'];
    if (status is String && existing.isNotEmpty) {
      if (!['booked', 'seated', 'completed', 'cancelled', 'no_show'].contains(status)) {
        throw const FormatException('Dining table reservation status is invalid.');
      }
      await txn.update('dining_table_reservations', {'status': status,
        'updated_at_utc_ms': payload['updated_at_utc_ms'] is int ? payload['updated_at_utc_ms'] : DateTime.now().toUtc().millisecondsSinceEpoch},
        where: 'id = ?', whereArgs: [id]);
      return;
    }
    final guest = payload['guest_name'], party = payload['party_size'], at = payload['reservation_at_utc_ms'];
    final duration = payload['duration_minutes'], key = payload['idempotency_key'];
    if (guest is! String || guest.trim().isEmpty || party is! int || party < 1 || party > 50 ||
        at is! int || duration is! int || duration < 15 || duration > 720 || key is! String || key.isEmpty) {
      throw const FormatException('Dining table reservation payload is incomplete.');
    }
    final tableId = payload['table_id'];
    if (tableId is String) {
      final table = await txn.query('dining_tables', columns: ['id'], where: 'id = ?', whereArgs: [tableId], limit: 1);
      if (table.isEmpty) throw const SyncDependencyPending('Waiting for the reserved dining table before applying its reservation.');
    }
    final now = DateTime.now().toUtc().millisecondsSinceEpoch;
    if (existing.isEmpty) {
      await txn.insert('dining_table_reservations', {
        'id': id, 'guest_name': guest.trim(), 'guest_phone': payload['guest_phone'],
        'party_size': party, 'reservation_at_utc_ms': at, 'duration_minutes': duration,
        'status': status is String ? status : 'booked', 'table_id': tableId,
        'notes': payload['notes'], 'idempotency_key': key, 'created_by_user_id': null,
        'created_at_utc_ms': payload['created_at_utc_ms'] is int ? payload['created_at_utc_ms'] : now,
        'updated_at_utc_ms': payload['updated_at_utc_ms'] is int ? payload['updated_at_utc_ms'] : now,
      });
    }
  }

  Future<void> _applyKitchenStation(
    Transaction txn, Map<String, Object?> event, Map<String, dynamic> payload,
  ) async {
    final id = payload['id'];
    final name = payload['name'];
    final active = payload['is_active'];
    final sort = payload['sort_order'];
    final created = payload['created_at_utc_ms'];
    final updated = payload['updated_at_utc_ms'];
    final printer = payload['printer_id'];
    if (id is! String || id.isEmpty || id != event['entity_id'] ||
        name is! String || name.trim().isEmpty || name.length > 80 ||
        active is! bool || sort is! int || created is! int || created <= 0 ||
        updated is! int || updated < created ||
        (printer != null && printer is! String)) {
      throw const FormatException('Kitchen station sync payload is invalid.');
    }
    final byId = await txn.query('kitchen_stations',
      where: 'id = ?', whereArgs: [id], limit: 1);
    final byName = await txn.query('kitchen_stations',
      where: 'name = ? COLLATE NOCASE AND id != ?',
      whereArgs: [name.trim(), id], limit: 1);
    if (byName.isNotEmpty) {
      throw StateError('Kitchen station name conflicts with a different master station.');
    }
    if (byId.isEmpty) {
      await txn.insert('kitchen_stations', {
        'id': id, 'name': name.trim(), 'printer_id': printer,
        'is_active': active ? 1 : 0, 'sort_order': sort,
        'created_at_utc_ms': created, 'updated_at_utc_ms': updated,
      });
    } else if ((byId.single['updated_at_utc_ms'] as int) <= updated) {
      await txn.update('kitchen_stations', {
        'name': name.trim(), 'printer_id': printer,
        'is_active': active ? 1 : 0, 'sort_order': sort,
        'updated_at_utc_ms': updated,
      }, where: 'id = ?', whereArgs: [id]);
    }
  }

  Future<void> _applyMenuItemKitchenStation(
    Transaction txn, Map<String, Object?> event, Map<String, dynamic> payload,
  ) async {
    final sku = payload['sku'];
    final stationId = payload['station_id'];
    final updated = payload['updated_at_utc_ms'];
    if (sku is! String || sku.trim().isEmpty || sku != event['entity_id'] ||
        stationId is! String || stationId.isEmpty ||
        updated is! int || updated <= 0) {
      throw const FormatException('Menu item kitchen route payload is invalid.');
    }
    final menu = await txn.query('menu_items', columns: ['id'],
      where: 'sku = ?', whereArgs: [sku.trim()], limit: 1);
    if (menu.isEmpty) {
      throw const SyncDependencyPending('Waiting for menu SKU before applying its kitchen route.');
    }
    final station = await txn.query('kitchen_stations',
      columns: ['id', 'is_active'], where: 'id = ?', whereArgs: [stationId], limit: 1);
    if (station.isEmpty || station.single['is_active'] != 1) {
      throw const SyncDependencyPending('Waiting for active kitchen station before applying its route.');
    }
    final current = await txn.query('menu_item_kitchen_stations',
      where: 'menu_item_id = ?', whereArgs: [menu.single['id']], limit: 1);
    if (current.isNotEmpty && (current.single['updated_at_utc_ms'] as int) > updated) return;
    await txn.insert('menu_item_kitchen_stations', {
      'menu_item_id': menu.single['id'], 'station_id': stationId,
      'updated_at_utc_ms': updated,
    }, conflictAlgorithm: ConflictAlgorithm.replace);
  }

  Future<void> _applyKotStatus(
    Transaction txn,
    Map<String, Object?> event,
    Map<String, dynamic> payload,
  ) async {
    final sourceDeviceId = event['source_device_id'] as String;
    final ticketId = payload['id'];
    final orderId = payload['order_id'];
    final status = payload['status'];
    final updatedAt = payload['updated_at_utc_ms'];

    if (ticketId is! String || ticketId.isEmpty ||
        ticketId != event['entity_id'] ||
        orderId is! String || orderId.isEmpty ||
        !['preparing', 'ready', 'served', 'cancelled'].contains(status) ||
        updatedAt is! int || updatedAt <= 0) {
      throw const FormatException('Kitchen status payload is missing valid required fields.');
    }

    final order = await _orderForSource(txn, orderId, sourceDeviceId, cloudSource: event['source_kind'] == 'cloud');
    final stationId = payload['station_id'];
    final tickets = stationId is String && stationId.isNotEmpty
        ? await txn.query('kot_tickets',
            where: 'order_id = ? AND station_id = ?',
            whereArgs: [orderId, stationId], limit: 2)
        : await txn.query('kot_tickets',
            where: 'order_id = ?', whereArgs: [orderId], limit: 2);
    // Older single-station clients did not include station_id. Preserve their
    // compatibility only when the order has exactly one master KOT.
    if (tickets.length != 1) {
      throw StateError('Master kitchen ticket is missing or ambiguous for this order station.');
    }
    final ticket = tickets.single;
    final current = ticket['status'] as String;
    if (current == status) return;

    const transitions = {
      'queued': 'preparing',
      'preparing': 'ready',
      'ready': 'served',
    };
    final isCancellation = status == 'cancelled';
    if (isCancellation) {
      if (current == 'served' || order['payment_status'] != 'unpaid' ||
          order['status'] == 'completed' || order['status'] == 'cancelled') {
        throw StateError('Kitchen ticket cannot be cancelled in its current order state.');
      }
    } else if (transitions[current] != status) {
      throw StateError('Kitchen ticket cannot move from $current to $status.');
    }

    final now = DateTime.now().toUtc().millisecondsSinceEpoch;
    await txn.update('kot_tickets', {
      'status': status,
      'updated_at_utc_ms': now,
      if (status == 'served' || status == 'cancelled') 'completed_at_utc_ms': now,
    }, where: 'id = ?', whereArgs: [ticket['id']]);
    await txn.update('kot_items', {
      'status': status, 'updated_at_utc_ms': updatedAt,
      if (status == 'preparing') 'started_at_utc_ms': updatedAt,
      if (status == 'ready') 'ready_at_utc_ms': updatedAt,
      if (status == 'served') 'served_at_utc_ms': updatedAt,
    }, where: 'kot_ticket_id = ?', whereArgs: [ticket['id']]);
    final siblingRows = await txn.query('kot_tickets',
      columns: ['status'], where: 'order_id = ?', whereArgs: [orderId]);
    final siblingStates = siblingRows.map((row) => row['status'] as String).toList();
    final orderStatus = siblingStates.isNotEmpty && siblingStates.every((s) => s == 'cancelled')
        ? 'cancelled'
        : siblingStates.every((s) => s == 'served' || s == 'cancelled')
            ? 'served'
            : siblingStates.every((s) => s == 'ready' || s == 'served' || s == 'cancelled')
                ? 'ready'
                : siblingStates.any((s) => s == 'preparing') ? 'preparing' : 'placed';
    await txn.update('orders', {
      'status': orderStatus,
      'updated_at_utc_ms': now,
      'synced_at_utc_ms': now,
    }, where: 'id = ?', whereArgs: [orderId]);
    await txn.insert('audit_logs', {
      'id': _id(),
      'actor_user_id': null,
      'action': 'terminal_kot_status_synced',
      'entity_type': 'kot_ticket',
      'entity_id': ticketId,
      'details_json': jsonEncode({
        'source_device_id': sourceDeviceId,
        'order_id': orderId,
        'from': current,
        'to': status,
        'source_updated_at_utc_ms': updatedAt,
      }),
      'created_at_utc_ms': now,
    });
  }

  Future<void> _applyKotItemEvent(
    Transaction txn,
    Map<String, Object?> event,
    Map<String, dynamic> payload,
  ) async {
    final sourceDeviceId = event['source_device_id'] as String;
    final itemId = payload['id'];
    final orderId = payload['order_id'];
    final orderItemId = payload['order_item_id'];
    final updatedAt = payload['updated_at_utc_ms'];
    if (itemId is! String || itemId.isEmpty || itemId != event['entity_id'] ||
        orderId is! String || orderId.isEmpty ||
        orderItemId is! String || orderItemId.isEmpty ||
        updatedAt is! int || updatedAt <= 0) {
      throw const FormatException('Kitchen item event is missing valid identity or timestamp fields.');
    }
    final order = await _orderForSource(txn, orderId, sourceDeviceId, cloudSource: event['source_kind'] == 'cloud');
    final rows = await txn.rawQuery('''
      SELECT ki.*, kt.id AS master_ticket_id
      FROM kot_items ki JOIN kot_tickets kt ON kt.id = ki.kot_ticket_id
      WHERE ki.order_item_id = ? AND kt.order_id = ?
      LIMIT 1
    ''', [orderItemId, orderId]);
    if (rows.isEmpty) {
      throw const SyncDependencyPending('Waiting for the master KOT item for this order line.');
    }
    final item = rows.single;
    final current = item['status'] as String;
    final kind = event['entity_type'] as String;
    final now = DateTime.now().toUtc().millisecondsSinceEpoch;
    String eventType;
    String? reason;
    Map<String, Object?> eventPayload;
    if (kind == 'kot_item_status') {
      final status = payload['status'];
      const transitions = {'queued': 'preparing', 'preparing': 'ready', 'ready': 'served'};
      if (status is! String || transitions[current] != status) {
        if (current == status) return;
        throw StateError('Kitchen item cannot move from $current to $status.');
      }
      await txn.update('kot_items', {
        'status': status, 'updated_at_utc_ms': updatedAt,
        if (status == 'preparing') 'started_at_utc_ms': updatedAt,
        if (status == 'ready') 'ready_at_utc_ms': updatedAt,
        if (status == 'served') 'served_at_utc_ms': updatedAt,
      }, where: 'id = ?', whereArgs: [item['id']]);
      eventType = status == 'preparing' ? 'item_started'
          : status == 'ready' ? 'item_ready' : 'item_served';
      eventPayload = {'from': current, 'to': status};
    } else if (kind == 'kot_item_cancelled') {
      reason = payload['reason'];
      if (reason is! String || reason.trim().isEmpty || reason.length > 500) {
        throw const FormatException('Kitchen item cancellation requires a valid reason.');
      }
      if (current == 'served' || order['payment_status'] != 'unpaid' ||
          order['status'] == 'completed' || order['status'] == 'cancelled') {
        throw StateError('Kitchen item cannot be cancelled in its current order state.');
      }
      if (current == 'cancelled') return;
      await txn.update('kot_items', {'status': 'cancelled', 'updated_at_utc_ms': updatedAt},
        where: 'id = ?', whereArgs: [item['id']]);
      eventType = 'item_cancelled';
      eventPayload = {'from': current, 'to': 'cancelled', 'reason': reason};
    } else {
      final quantity = payload['quantity_milli'];
      reason = payload['reason'];
      final note = payload['kitchen_note'];
      if (quantity is! int || quantity <= 0 || reason is! String ||
          reason.trim().isEmpty || reason.length > 500 ||
          (note != null && (note is! String || note.length > 500))) {
        throw const FormatException('Kitchen item modification fields are invalid.');
      }
      if (['ready', 'served', 'cancelled'].contains(current)) {
        throw StateError('Ready, served, or cancelled items cannot be modified.');
      }
      await txn.update('kot_items', {
        'quantity_milli': quantity, 'updated_at_utc_ms': updatedAt,
      }, where: 'id = ?', whereArgs: [item['id']]);
      eventType = 'item_modified';
      eventPayload = {'old_quantity_milli': item['quantity_milli'],
        'quantity_milli': quantity, 'kitchen_note': note, 'reason': reason};
    }
    final idem = event['idempotency_key'] as String;
    final prior = await txn.query('kot_ticket_events',
      columns: ['id'], where: 'idempotency_key = ?', whereArgs: ['sync:$sourceDeviceId:$idem'],
      limit: 1);
    if (prior.isEmpty) {
      await txn.insert('kot_ticket_events', {
        'id': _id(), 'kot_ticket_id': item['master_ticket_id'],
        'kot_item_id': item['id'], 'event_type': eventType,
        'reason': reason, 'payload_json': jsonEncode(eventPayload),
        'idempotency_key': 'sync:$sourceDeviceId:$idem',
        'actor_user_id': null, 'created_at_utc_ms': updatedAt,
      });
    }
    final ticketItems = await txn.query('kot_items',
      columns: ['status'], where: 'kot_ticket_id = ?', whereArgs: [item['master_ticket_id']]);
    final states = ticketItems.map((row) => row['status'] as String).toList();
    final ticketStatus = states.every((s) => s == 'cancelled') ? 'cancelled'
        : states.every((s) => s == 'served' || s == 'cancelled') ? 'served'
        : states.every((s) => s == 'ready' || s == 'served' || s == 'cancelled') ? 'ready'
        : states.any((s) => s == 'preparing') ? 'preparing' : 'queued';
    await txn.update('kot_tickets', {
      'status': ticketStatus, 'updated_at_utc_ms': now,
      if (ticketStatus == 'served' || ticketStatus == 'cancelled') 'completed_at_utc_ms': now,
    }, where: 'id = ?', whereArgs: [item['master_ticket_id']]);
    final tickets = await txn.query('kot_tickets',
      columns: ['status'], where: 'order_id = ?', whereArgs: [orderId]);
    final ticketStates = tickets.map((row) => row['status'] as String).toList();
    final orderStatus = ticketStates.isNotEmpty && ticketStates.every((s) => s == 'cancelled') ? 'cancelled'
        : ticketStates.every((s) => s == 'served' || s == 'cancelled') ? 'served'
        : ticketStates.every((s) => s == 'ready' || s == 'served' || s == 'cancelled') ? 'ready'
        : ticketStates.any((s) => s == 'preparing') ? 'preparing' : 'placed';
    await txn.update('orders', {'status': orderStatus, 'updated_at_utc_ms': now,
      'synced_at_utc_ms': now}, where: 'id = ?', whereArgs: [orderId]);
  }

  Future<void> _applySplitBill(
    Transaction txn,
    Map<String, Object?> event,
    Map<String, dynamic> payload,
  ) async {
    final sourceDeviceId = event['source_device_id'] as String;
    final id = payload['id'];
    final orderId = payload['order_id'];
    final billNumber = payload['bill_number'];
    final total = payload['total_paise'];
    final discount = payload['discount_paise'] ?? 0;
    final taxAdjustment = payload['tax_adjustment_paise'] ?? 0;
    final serviceCharge = payload['service_charge_paise'] ?? 0;
    final idempotencyKey = payload['idempotency_key'];
    final createdAt = payload['created_at_utc_ms'];
    final items = payload['items'];
    if (id is! String || id.isEmpty || id != event['entity_id'] ||
        orderId is! String || orderId.isEmpty ||
        billNumber is! String || billNumber.isEmpty ||
        total is! int || total < 0 ||
        discount is! int || discount < 0 ||
        taxAdjustment is! int || taxAdjustment < 0 ||
        serviceCharge is! int || serviceCharge < 0 ||
        idempotencyKey is! String || idempotencyKey.isEmpty ||
        createdAt is! int || createdAt <= 0 || items is! List || items.isEmpty) {
      throw const FormatException('Split bill payload is missing valid required fields.');
    }
    final existing = await txn.query('split_bills',
      where: 'id = ? OR idempotency_key = ?',
      whereArgs: [id, 'sync:$sourceDeviceId:$id'], limit: 1);
    if (existing.isNotEmpty) {
      final row = existing.single;
      if (row['id'] != id || row['order_id'] != orderId ||
          row['bill_number'] != billNumber || row['total_paise'] != total ||
          (row['discount_paise'] ?? 0) != discount ||
          (row['tax_adjustment_paise'] ?? 0) != taxAdjustment ||
          (row['service_charge_paise'] ?? 0) != serviceCharge) {
        throw StateError('Incoming split bill conflicts with an existing bill.');
      }
      final priorItems = await txn.query('split_bill_items',
        where: 'split_bill_id = ?', whereArgs: [id]);
      final incomingById = <String, Map<String, dynamic>>{};
      for (final raw in items) {
        if (raw is! Map<String, dynamic> || raw['id'] is! String || (raw['id'] as String).isEmpty) {
          throw const FormatException('Split bill item identity is invalid.');
        }
        incomingById[raw['id'] as String] = raw;
      }
      if (incomingById.length != items.length || priorItems.length != incomingById.length ||
          priorItems.any((priorItem) {
            final incoming = incomingById[priorItem['id']];
            return incoming == null ||
                incoming['order_item_id'] != priorItem['order_item_id'] ||
                incoming['quantity_milli'] != priorItem['quantity_milli'] ||
                incoming['line_total_paise'] != priorItem['line_total_paise'];
          })) {
        throw StateError('Incoming split bill item allocations conflict with the existing bill.');
      }
      return;
    }
    await _orderForSource(txn, orderId, sourceDeviceId, cloudSource: event['source_kind'] == 'cloud');
    var calculatedTotal = 0;
    final parsedItems = <Map<String, Object?>>[];
    for (final raw in items) {
      if (raw is! Map<String, dynamic>) {
        throw const FormatException('Split bill item must be an object.');
      }
      final itemId = raw['id'];
      final orderItemId = raw['order_item_id'];
      final quantity = raw['quantity_milli'];
      final amount = raw['line_total_paise'];
      if (itemId is! String || itemId.isEmpty ||
          orderItemId is! String || orderItemId.isEmpty ||
          quantity is! int || quantity <= 0 ||
          amount is! int || amount < 0) {
        throw const FormatException('Split bill item fields are invalid.');
      }
      final sourceItems = await txn.query('order_items',
        where: 'id = ? AND order_id = ?', whereArgs: [orderItemId, orderId], limit: 1);
      if (sourceItems.isEmpty) {
        throw const SyncDependencyPending('Waiting for split bill source order items.');
      }
      final priorAllocations = await txn.rawQuery('''
        SELECT COALESCE(SUM(sbi.quantity_milli), 0) AS allocated
        FROM split_bill_items sbi
        JOIN split_bills sb ON sb.id = sbi.split_bill_id
        WHERE sb.order_id = ? AND sbi.order_item_id = ?
      ''', [orderId, orderItemId]);
      final sourceQuantity = sourceItems.single['quantity_milli'] as int;
      final alreadyAllocated = priorAllocations.single['allocated'] as int;
      final currentBillAllocated = parsedItems.where((x) => x['order_item_id'] == orderItemId)
        .fold<int>(0, (sum, x) => sum + (x['quantity_milli'] as int));
      if (alreadyAllocated + currentBillAllocated + quantity > sourceQuantity) {
        throw StateError('Split bill events over-allocate an order item quantity.');
      }
      parsedItems.add({'id': itemId, 'split_bill_id': id,
        'order_item_id': orderItemId, 'quantity_milli': quantity,
        'line_total_paise': amount});
      calculatedTotal += amount;
    }
    if (calculatedTotal - discount - taxAdjustment + serviceCharge != total ||
        discount + taxAdjustment > calculatedTotal) {
      throw StateError('Split bill total does not match its allocated items and adjustments.');
    }
    final now = DateTime.now().toUtc().millisecondsSinceEpoch;
    await txn.insert('split_bills', {'id': id, 'order_id': orderId,
      'bill_number': billNumber, 'total_paise': total,
      'discount_paise': discount, 'tax_adjustment_paise': taxAdjustment,
      'service_charge_paise': serviceCharge, 'status': 'open',
      'idempotency_key': 'sync:$sourceDeviceId:$id', 'created_at_utc_ms': createdAt});
    for (final item in parsedItems) {
      await txn.insert('split_bill_items', item);
    }
    await txn.insert('audit_logs', {'id': _id(), 'actor_user_id': null,
      'action': 'terminal_split_bill_synced', 'entity_type': 'split_bill',
      'entity_id': id, 'details_json': jsonEncode({'source_device_id': sourceDeviceId,
        'order_id': orderId, 'bill_number': billNumber}), 'created_at_utc_ms': now});
  }

  Future<void> _applyPayment(
    Transaction txn,
    Map<String, Object?> event,
    Map<String, dynamic> payload,
  ) async {
    final sourceDeviceId = event['source_device_id'] as String;
    final paymentId = payload['id'];
    final orderId = payload['order_id'];
    final method = payload['method'];
    final provider = payload['provider'] ?? 'manual';
    final amount = payload['amount_paise'];
    final createdAt = payload['created_at_utc_ms'];
    final reference = payload['reference_number'];
    final billId = payload['bill_id'];

    if (paymentId is! String || paymentId.isEmpty ||
        paymentId != event['entity_id'] ||
        orderId is! String || orderId.isEmpty ||
        !['cash', 'upi', 'card', 'other'].contains(method) ||
        !['manual', 'razorpay'].contains(provider) ||
        (provider == 'razorpay' && method != 'other') ||
        amount is! int || amount <= 0 ||
        createdAt is! int || createdAt <= 0 ||
        (reference != null && reference is! String) ||
        (billId != null && (billId is! String || billId.isEmpty))) {
      throw const FormatException('Payment payload is missing valid required fields.');
    }

    final existing = await txn.query('payments',
      where: 'id = ? OR idempotency_key = ?',
      whereArgs: [paymentId, 'sync:$sourceDeviceId:$paymentId'], limit: 1);
    if (existing.isNotEmpty) {
      final row = existing.single;
      String? normalizedReference(Object? value) {
        if (value is! String) return null;
        final trimmed = value.trim();
        return trimmed.isEmpty ? null : trimmed;
      }

      if (row['id'] != paymentId || row['order_id'] != orderId ||
          row['payment_method'] != method || row['payment_provider'] != provider ||
          row['amount_paise'] != amount ||
          row['device_id'] != sourceDeviceId || row['bill_id'] != billId ||
          normalizedReference(row['reference_number']) !=
              normalizedReference(reference)) {
        throw StateError('Incoming payment conflicts with an existing master payment.');
      }
      return;
    }

    final order = await _orderForSource(txn, orderId, sourceDeviceId, cloudSource: event['source_kind'] == 'cloud');
    if (order['status'] == 'cancelled' || order['payment_status'] == 'refunded') {
      throw StateError('Payment cannot be applied to a cancelled or refunded order.');
    }
    final paidRows = await txn.rawQuery(
      "SELECT COALESCE(SUM(amount_paise), 0) AS paid FROM payments WHERE order_id = ? AND status = 'captured'",
      [orderId],
    );
    final paid = paidRows.single['paid'] as int;
    final total = order['total_paise'] as int;
    if (amount > total - paid) {
      throw StateError('Incoming payment exceeds the order outstanding balance.');
    }

    Map<String, Object?>? splitBill;
    if (billId != null) {
      final billRows = await txn.query('split_bills',
        where: 'id = ?', whereArgs: [billId], limit: 1);
      if (billRows.isEmpty) {
        throw const SyncDependencyPending('Waiting for source split bill before applying its payment.');
      }
      splitBill = billRows.single;
      if (splitBill['order_id'] != orderId) {
        throw StateError('Payment references a split bill from a different order.');
      }
      final billPaidRows = await txn.rawQuery(
        "SELECT COALESCE(SUM(amount_paise), 0) AS paid FROM payments WHERE bill_id = ? AND status = 'captured'",
        [billId]);
      final billPaid = billPaidRows.single['paid'] as int;
      if (amount > (splitBill['total_paise'] as int) - billPaid) {
        throw StateError('Incoming payment exceeds split bill outstanding balance.');
      }
    }

    final now = DateTime.now().toUtc().millisecondsSinceEpoch;
    await txn.insert('payments', {
      'id': paymentId,
      'order_id': orderId,
      'bill_id': billId,
      'payment_method': method,
      'payment_provider': provider,
      'amount_paise': amount,
      'reference_number': reference,
      'status': 'captured',
      'idempotency_key': 'sync:$sourceDeviceId:$paymentId',
      'device_id': sourceDeviceId,
      'created_at_utc_ms': createdAt,
    });
    if (splitBill != null) {
      final nextBillPaidRows = await txn.rawQuery(
        "SELECT COALESCE(SUM(amount_paise), 0) AS paid FROM payments WHERE bill_id = ? AND status = 'captured'",
        [billId]);
      if (nextBillPaidRows.single['paid'] == splitBill['total_paise']) {
        await txn.update('split_bills', {'status': 'paid'}, where: 'id = ?', whereArgs: [billId]);
      }
    }
    await txn.update('orders', {
      'payment_status': paid + amount == total ? 'paid' : 'partial',
      'updated_at_utc_ms': now,
      'synced_at_utc_ms': now,
    }, where: 'id = ?', whereArgs: [orderId]);
    await txn.insert('audit_logs', {
      'id': _id(),
      'actor_user_id': null,
      'action': 'terminal_payment_synced',
      'entity_type': 'payment',
      'entity_id': paymentId,
      'details_json': jsonEncode({
        'source_device_id': sourceDeviceId,
        'order_id': orderId,
        'amount_paise': amount,
        'method': method,
        'provider': provider,
      }),
      'created_at_utc_ms': now,
    });
  }

  Future<void> _applyRefund(
    Transaction txn,
    Map<String, Object?> event,
    Map<String, dynamic> payload,
  ) async {
    final sourceDeviceId = event['source_device_id'] as String;
    final refundId = payload['id'];
    final paymentId = payload['payment_id'];
    final orderId = payload['order_id'];
    final amount = payload['amount_paise'];
    final reason = payload['reason'];
    final createdAt = payload['created_at_utc_ms'];

    if (refundId is! String || refundId.isEmpty ||
        refundId != event['entity_id'] ||
        paymentId is! String || paymentId.isEmpty ||
        orderId is! String || orderId.isEmpty ||
        amount is! int || amount <= 0 ||
        reason is! String || reason.trim().isEmpty || reason.length > 500 ||
        createdAt is! int || createdAt <= 0 ||
        payload.keys.any((key) => ![
          'id', 'payment_id', 'order_id', 'amount_paise', 'reason',
          'created_at_utc_ms',
        ].contains(key))) {
      throw const FormatException('Refund payload is missing valid required fields.');
    }

    final masterKey = 'sync:$sourceDeviceId:$refundId';
    final existing = await txn.query(
      'refunds',
      where: 'id = ? OR idempotency_key = ?',
      whereArgs: [refundId, masterKey],
      limit: 1,
    );
    if (existing.isNotEmpty) {
      final row = existing.single;
      if (row['id'] != refundId || row['payment_id'] != paymentId ||
          row['order_id'] != orderId || row['amount_paise'] != amount ||
          row['reason'] != reason.trim()) {
        throw StateError('Incoming refund conflicts with an existing master refund.');
      }
      return;
    }

    final payments = await txn.query('payments',
      where: 'id = ?', whereArgs: [paymentId], limit: 1);
    if (payments.isEmpty) {
      throw const SyncDependencyPending('Waiting for the source payment before applying its refund.');
    }
    final payment = payments.single;
    if (payment['order_id'] != orderId || payment['device_id'] != sourceDeviceId) {
      throw StateError('Refund references a payment belonging to a different order or terminal.');
    }
    if (payment['status'] != 'captured' || payment['amount_paise'] != amount) {
      throw StateError('Refund must match one captured payment in full.');
    }

    final order = await _orderForSource(txn, orderId, sourceDeviceId, cloudSource: event['source_kind'] == 'cloud');
    if (order['payment_status'] != 'paid') {
      if (order['payment_status'] == 'unpaid' ||
          order['payment_status'] == 'partial') {
        throw const SyncDependencyPending('Waiting for all source payments before applying the refund.');
      }
      throw StateError('Only a fully paid order can accept terminal refund events.');
    }

    final now = DateTime.now().toUtc().millisecondsSinceEpoch;
    await txn.insert('refunds', {
      'id': refundId,
      'payment_id': paymentId,
      'order_id': orderId,
      'amount_paise': amount,
      'reason': reason.trim(),
      'idempotency_key': masterKey,
      'created_by_user_id': null,
      'created_at_utc_ms': createdAt,
    });
    await txn.update('payments', {'status': 'refunded'},
      where: 'id = ?', whereArgs: [paymentId]);

    final remaining = await txn.query(
      'payments',
      columns: ['id'],
      where: "order_id = ? AND status != 'refunded'",
      whereArgs: [orderId],
      limit: 1,
    );
    if (remaining.isEmpty) {
      final totals = await txn.rawQuery(
        'SELECT COALESCE(SUM(amount_paise), 0) AS paid FROM payments WHERE order_id = ?',
        [orderId],
      );
      final refunds = await txn.rawQuery(
        'SELECT COALESCE(SUM(amount_paise), 0) AS refunded FROM refunds WHERE order_id = ?',
        [orderId],
      );
      if (totals.single['paid'] == order['total_paise'] &&
          refunds.single['refunded'] == totals.single['paid']) {
        await txn.update('orders', {
          'payment_status': 'refunded',
          'updated_at_utc_ms': now,
          'synced_at_utc_ms': now,
        }, where: 'id = ?', whereArgs: [orderId]);
      }
    }
    await txn.insert('audit_logs', {
      'id': _id(),
      'actor_user_id': null,
      'action': 'terminal_refund_synced',
      'entity_type': 'refund',
      'entity_id': refundId,
      'details_json': jsonEncode({
        'source_device_id': sourceDeviceId,
        'payment_id': paymentId,
        'order_id': orderId,
        'amount_paise': amount,
        'reason': reason.trim(),
      }),
      'created_at_utc_ms': now,
    });
  }

  Future<void> _applyKioskOrderToken(
    Transaction txn,
    Map<String, Object?> event,
    Map<String, dynamic> payload,
  ) async {
    final orderId = payload['order_id'];
    final token = payload['kiosk_token'];
    final outletId = payload['outlet_id'];
    final businessDay = payload['business_day'];
    final updatedAt = payload['updated_at_utc_ms'];
    if (orderId is! String || orderId.isEmpty ||
        orderId != event['entity_id'] || payload['id'] != orderId ||
        token is! int || token <= 0 ||
        outletId is! String || outletId.trim().isEmpty || outletId.length > 100 ||
        businessDay is! String || !RegExp(r'^\\d{4}-\\d{2}-\\d{2}    Transaction txn,
    Map<String, Object?> event,
    Map<String, dynamic> payload,
  ) async {
    final sourceDeviceId = event['source_device_id'] as String;
    final orderId = payload['id'];
    final paymentStatus = payload['payment_status'];
    final updatedAt = payload['updated_at_utc_ms'];
    if (orderId is! String || orderId.isEmpty ||
        orderId != event['entity_id'] || paymentStatus != 'refunded' ||
        updatedAt is! int || updatedAt <= 0 ||
        payload.keys.any((key) =>
            !['id', 'payment_status', 'updated_at_utc_ms'].contains(key))) {
      throw const FormatException('Order payment-status payload is invalid.');
    }

    final order = await _orderForSource(txn, orderId, sourceDeviceId, cloudSource: event['source_kind'] == 'cloud');
    if (order['payment_status'] == 'refunded') return;

    final payments = await txn.query('payments',
      where: 'order_id = ?', whereArgs: [orderId]);
    final refunds = await txn.rawQuery(
      'SELECT COALESCE(SUM(amount_paise), 0) AS total FROM refunds WHERE order_id = ?',
      [orderId]);
    final paidTotal = payments.fold<int>(
      0, (sum, row) => sum + (row['amount_paise'] as int));
    final allRefunded = payments.isNotEmpty &&
        payments.every((row) => row['status'] == 'refunded') &&
        refunds.single['total'] == paidTotal &&
        paidTotal == order['total_paise'];
    if (!allRefunded) {
      throw const SyncDependencyPending('Waiting for all refund events before marking the order refunded.');
    }

    final now = DateTime.now().toUtc().millisecondsSinceEpoch;
    await txn.update('orders', {
      'payment_status': 'refunded',
      'updated_at_utc_ms': now,
      'synced_at_utc_ms': now,
    }, where: 'id = ?', whereArgs: [orderId]);
    await txn.insert('audit_logs', {
      'id': _id(),
      'actor_user_id': null,
      'action': 'terminal_order_refund_status_synced',
      'entity_type': 'order',
      'entity_id': orderId,
      'details_json': jsonEncode({
        'source_device_id': sourceDeviceId,
        'source_updated_at_utc_ms': updatedAt,
      }),
      'created_at_utc_ms': now,
    });
  }


  int _modifierTimestamp(dynamic value, int fallback) {
    if (value is int && value > 0) return value;
    if (value is String) {
      final parsed = DateTime.tryParse(value);
      if (parsed != null) return parsed.toUtc().millisecondsSinceEpoch;
    }
    return fallback;
  }

  Future<void> _applyMenuOptionGroup(
    Transaction txn, Map<String, Object?> event, Map<String, dynamic> payload,
  ) async {
    final id = payload['id'] ?? event['entity_id'];
    final itemId = payload['menu_item_id'];
    final name = payload['name'];
    final type = payload['option_type'];
    final mode = payload['selection_mode'] ?? 'multiple';
    final min = payload['min_selections'] ?? 0;
    final max = payload['max_selections'] ?? 20;
    final isRequired = payload['is_required'] ?? false;
    final active = payload['is_active'] ?? true;
    final sort = payload['sort_order'] ?? 0;
    if (id is! String || id.isEmpty || id != event['entity_id'] ||
        itemId is! String || itemId.isEmpty ||
        name is! String || name.trim().isEmpty || name.length > 80 ||
        !['variant', 'addon'].contains(type) ||
        !['single', 'multiple'].contains(mode) ||
        min is! int || max is! int || min < 0 || max < 1 || max > 20 || min > max ||
        (isRequired is! bool) || (active is! bool) || sort is! int ||
        (mode == 'single' && max != 1)) {
      throw const FormatException('Web menu option group payload is invalid.');
    }
    final menuRows = await txn.query('menu_items', columns: ['id'],
      where: 'id = ?', whereArgs: [itemId], limit: 1);
    if (menuRows.isEmpty) {
      throw const SyncDependencyPending('Waiting for the menu item before applying its modifier group.');
    }
    final menuItemId = menuRows.single['id'] as String;
    final existing = await txn.query('menu_modifier_groups',
      where: 'id = ?', whereArgs: [id], limit: 1);
    if (existing.isNotEmpty && existing.single['id'] != id) {
      throw StateError('Modifier group identity conflicts with an existing local group.');
    }
    final now = DateTime.now().toUtc().millisecondsSinceEpoch;
    final created = _modifierTimestamp(payload['created_at'], now);
    final updated = _modifierTimestamp(payload['updated_at'], now);
    final selectionMax = max;
    if (existing.isEmpty) {
      await txn.insert('menu_modifier_groups', {
        'id': id, 'name': name.trim(), 'modifier_type': type,
        'selection_min': min, 'selection_max': selectionMax,
        'is_active': active ? 1 : 0,
        'created_at_utc_ms': created, 'updated_at_utc_ms': updated,
      });
    } else {
      if (existing.single['modifier_type'] != type) {
        throw StateError('Modifier group type cannot change across synchronized clients.');
      }
      await txn.update('menu_modifier_groups', {
        'name': name.trim(), 'selection_min': min, 'selection_max': selectionMax,
        'is_active': active ? 1 : 0, 'updated_at_utc_ms': updated,
      }, where: 'id = ?', whereArgs: [id]);
    }
    await txn.insert('menu_item_modifier_groups', {
      'menu_item_id': menuItemId, 'group_id': id, 'sort_order': sort,
    }, conflictAlgorithm: ConflictAlgorithm.replace);
  }

  Future<void> _applyMenuItemOption(
    Transaction txn, Map<String, Object?> event, Map<String, dynamic> payload,
  ) async {
    final id = payload['id'] ?? event['entity_id'];
    final itemId = payload['menu_item_id'];
    final groupId = payload['option_group_id'];
    final name = payload['name'];
    final type = payload['option_type'];
    final price = payload['price_delta_paise'];
    final active = payload['is_active'] ?? true;
    final sort = payload['sort_order'] ?? 0;
    if (id is! String || id.isEmpty || id != event['entity_id'] ||
        itemId is! String || itemId.isEmpty || groupId is! String || groupId.isEmpty ||
        name is! String || name.trim().isEmpty || name.length > 80 ||
        !['variant', 'addon'].contains(type) ||
        price is! int || price < 0 || price > 100000000 ||
        active is! bool || sort is! int) {
      throw const FormatException('Web menu item option payload is invalid.');
    }
    final menuRows = await txn.query('menu_items', columns: ['id'],
      where: 'id = ?', whereArgs: [itemId], limit: 1);
    if (menuRows.isEmpty) {
      throw const SyncDependencyPending('Waiting for the menu item before applying its modifier option.');
    }
    final menuItemId = menuRows.single['id'] as String;
    final groups = await txn.query('menu_modifier_groups',
      where: 'id = ?', whereArgs: [groupId], limit: 1);
    if (groups.isEmpty) {
      throw const SyncDependencyPending('Waiting for the modifier group before applying its option.');
    }
    final assignments = await txn.query('menu_item_modifier_groups',
      where: 'menu_item_id = ? AND group_id = ?',
      whereArgs: [menuItemId, groupId], limit: 1);
    if (assignments.isEmpty) {
      await txn.insert('menu_item_modifier_groups', {
        'menu_item_id': menuItemId, 'group_id': groupId, 'sort_order': 0,
      }, conflictAlgorithm: ConflictAlgorithm.ignore);
    }
    if (groups.single['modifier_type'] != type) {
      throw StateError('Modifier option type does not match its group.');
    }
    final existing = await txn.query('menu_modifier_options',
      where: 'id = ?', whereArgs: [id], limit: 1);
    final now = DateTime.now().toUtc().millisecondsSinceEpoch;
    final created = _modifierTimestamp(payload['created_at'], now);
    final updated = _modifierTimestamp(payload['updated_at'], now);
    if (existing.isEmpty) {
      final duplicate = await txn.query('menu_modifier_options', columns: ['id'],
        where: 'group_id = ? AND name = ? COLLATE NOCASE AND id != ?',
        whereArgs: [groupId, name.trim(), id], limit: 1);
      if (duplicate.isNotEmpty) {
        throw StateError('Modifier option name conflicts with another option in this group.');
      }
      await txn.insert('menu_modifier_options', {
        'id': id, 'group_id': groupId, 'name': name.trim(),
        'price_delta_paise': price, 'is_available': active ? 1 : 0,
        'sort_order': sort, 'created_at_utc_ms': created,
        'updated_at_utc_ms': updated,
      });
    } else {
      if (existing.single['group_id'] != groupId) {
        throw StateError('Modifier option cannot move between groups during synchronization.');
      }
      await txn.update('menu_modifier_options', {
        'name': name.trim(), 'price_delta_paise': price,
        'is_available': active ? 1 : 0, 'sort_order': sort,
        'updated_at_utc_ms': updated,
      }, where: 'id = ?', whereArgs: [id]);
    }
  }

  Future<void> _applyMenuCustomization(
    Transaction txn,
    Map<String, Object?> event,
    Map<String, dynamic> payload,
  ) async {
    final kind = payload['kind'];
    if (kind == 'group') {
      final id = payload['id'];
      final name = payload['name'];
      final type = payload['modifier_type'];
      final min = payload['selection_min'];
      final max = payload['selection_max'];
      final active = payload['is_active'];
      final created = payload['created_at_utc_ms'];
      final updated = payload['updated_at_utc_ms'];
      if (id is! String || id.isEmpty || id != event['entity_id'] ||
          name is! String || name.trim().isEmpty ||
          !['variant', 'addon'].contains(type) || min is! int || max is! int ||
          min < 0 || max < min || max > 50 || (type == 'variant' && max != 1) ||
          active is! int || ![0, 1].contains(active) ||
          created is! int || created <= 0 || updated is! int || updated <= 0) {
        throw const FormatException('Modifier group sync payload is invalid.');
      }
      final existing = await txn.query('menu_modifier_groups',
        where: 'id = ?', whereArgs: [id], limit: 1);
      if (existing.isEmpty) {
        await txn.insert('menu_modifier_groups', {
          'id': id, 'name': name.trim(), 'modifier_type': type,
          'selection_min': min, 'selection_max': max, 'is_active': active,
          'created_at_utc_ms': created, 'updated_at_utc_ms': updated,
        });
      } else {
        await txn.update('menu_modifier_groups', {
          'name': name.trim(), 'modifier_type': type,
          'selection_min': min, 'selection_max': max, 'is_active': active,
          'updated_at_utc_ms': updated,
        }, where: 'id = ?', whereArgs: [id]);
      }
      return;
    }
    if (kind == 'option') {
      final id = payload['id'];
      final groupId = payload['group_id'];
      final name = payload['name'];
      final price = payload['price_delta_paise'];
      final available = payload['is_available'];
      final sort = payload['sort_order'];
      final created = payload['created_at_utc_ms'];
      final updated = payload['updated_at_utc_ms'];
      if (id is! String || id.isEmpty || id != event['entity_id'] ||
          groupId is! String || groupId.isEmpty ||
          name is! String || name.trim().isEmpty || price is! int || price < 0 ||
          available is! int || ![0, 1].contains(available) || sort is! int ||
          created is! int || created <= 0 || updated is! int || updated <= 0) {
        throw const FormatException('Modifier option sync payload is invalid.');
      }
      final group = await txn.query('menu_modifier_groups',
        where: 'id = ?', whereArgs: [groupId], limit: 1);
      if (group.isEmpty) throw const SyncDependencyPending('Waiting for modifier group before applying its option.');
      final existing = await txn.query('menu_modifier_options',
        where: 'id = ?', whereArgs: [id], limit: 1);
      if (existing.isEmpty) {
        await txn.insert('menu_modifier_options', {
          'id': id, 'group_id': groupId, 'name': name.trim(),
          'price_delta_paise': price, 'is_available': available,
          'sort_order': sort, 'created_at_utc_ms': created,
          'updated_at_utc_ms': updated,
        });
      } else {
        await txn.update('menu_modifier_options', {
          'name': name.trim(), 'price_delta_paise': price,
          'is_available': available, 'sort_order': sort,
          'updated_at_utc_ms': updated,
        }, where: 'id = ? AND group_id = ?', whereArgs: [id, groupId]);
      }
      return;
    }
    if (kind == 'assignment') {
      final sku = payload['sku'];
      final groupId = payload['group_id'];
      final assigned = payload['assigned'];
      final sort = payload['sort_order'];
      if (sku is! String || sku.trim().isEmpty || groupId is! String ||
          groupId.isEmpty || assigned is! bool || sort is! int ||
          event['entity_id'] != '${sku.trim()}:$groupId') {
        throw const FormatException('Modifier assignment sync payload is invalid.');
      }
      final groups = await txn.query('menu_modifier_groups',
        columns: ['id'], where: 'id = ?', whereArgs: [groupId], limit: 1);
      if (groups.isEmpty) throw const SyncDependencyPending('Waiting for modifier group before applying its menu assignment.');
      final menu = await txn.query('menu_items', columns: ['id'],
        where: 'sku = ?', whereArgs: [sku.trim()], limit: 1);
      if (menu.isEmpty) throw const SyncDependencyPending('Waiting for shared menu SKU before applying modifier assignment.');
      if (assigned) {
        await txn.insert('menu_item_modifier_groups', {
          'menu_item_id': menu.single['id'], 'group_id': groupId,
          'sort_order': sort,
        }, conflictAlgorithm: ConflictAlgorithm.replace);
      } else {
        await txn.delete('menu_item_modifier_groups',
          where: 'menu_item_id = ? AND group_id = ?',
          whereArgs: [menu.single['id'], groupId]);
      }
      return;
    }
    throw const FormatException('Unsupported menu customization event kind.');
  }

  Future<void> _applySupplier(
    Transaction txn,
    Map<String, Object?> event,
    Map<String, dynamic> payload,
  ) async {
    final supplierId = payload['id'];
    final name = payload['name'];
    final active = payload['is_active'];
    final createdAt = payload['created_at_utc_ms'];
    final updatedAt = payload['updated_at_utc_ms'];
    final phone = payload['phone'];
    final email = payload['email'];
    final gstin = payload['gstin'];
    final address = payload['address'];
    if (supplierId is! String || supplierId.isEmpty ||
        supplierId != event['entity_id'] ||
        name is! String || name.trim().isEmpty || name.length > 120 ||
        active is! bool || createdAt is! int || createdAt <= 0 ||
        updatedAt is! int || updatedAt < createdAt ||
        (phone != null && (phone is! String || phone.length > 40)) ||
        (email != null && (email is! String || email.length > 254 ||
          !RegExp(r'^[^\s@]+@[^\s@]+\.[^\s@]+$').hasMatch(email))) ||
        (gstin != null && (gstin is! String ||
          !RegExp(r'^[0-9A-Z]{15}$').hasMatch(gstin))) ||
        (address != null && (address is! String || address.length > 500))) {
      throw const FormatException('Supplier sync payload is invalid.');
    }
    final existing = await txn.query('suppliers',
      where: 'id = ?', whereArgs: [supplierId], limit: 1);
    if (existing.isNotEmpty) {
      final current = existing.single;
      final currentUpdated = current['updated_at_utc_ms'] as int;
      if (currentUpdated > updatedAt) return;
      if (currentUpdated == updatedAt) {
        final identical = current['name'] == name.trim() &&
            current['phone'] == phone && current['email'] == email &&
            current['gstin'] == gstin && current['address'] == address &&
            current['is_active'] == (active ? 1 : 0);
        if (identical) return;
        throw StateError('Supplier update conflicts with an existing record at the same version.');
      }
      final nameOwner = await txn.query('suppliers', columns: ['id'],
        where: 'name = ? COLLATE NOCASE AND id != ?',
        whereArgs: [name.trim(), supplierId], limit: 1);
      if (nameOwner.isNotEmpty) {
        throw StateError('Another master supplier already uses this name.');
      }
      await txn.update('suppliers', {
        'name': name.trim(), 'phone': phone, 'email': email,
        'gstin': gstin, 'address': address,
        'is_active': active ? 1 : 0,
        'updated_at_utc_ms': updatedAt,
      }, where: 'id = ?', whereArgs: [supplierId]);
    } else {
      final duplicateName = await txn.query('suppliers', columns: ['id'],
        where: 'name = ? COLLATE NOCASE',
        whereArgs: [name.trim()], limit: 1);
      if (duplicateName.isNotEmpty) {
        throw StateError('A different master supplier already uses this name.');
      }
      await txn.insert('suppliers', {
        'id': supplierId, 'name': name.trim(), 'phone': phone,
        'email': email, 'gstin': gstin, 'address': address,
        'is_active': active ? 1 : 0,
        'created_at_utc_ms': createdAt,
        'updated_at_utc_ms': updatedAt,
      });
    }
    await txn.insert('audit_logs', {
      'id': _id(), 'actor_user_id': null,
      'action': 'terminal_supplier_synced',
      'entity_type': 'supplier', 'entity_id': supplierId,
      'details_json': jsonEncode({
        'source_device_id': event['source_device_id'],
        'updated_at_utc_ms': updatedAt,
      }),
      'created_at_utc_ms': DateTime.now().toUtc().millisecondsSinceEpoch,
    });
  }

  Future<bool> _applyPurchase(
    Transaction txn,
    Map<String, Object?> event,
    Map<String, dynamic> payload,
  ) async {
    final sourceDeviceId = event['source_device_id'] as String;
    final sourceEventKey = event['idempotency_key'] as String;
    final purchaseId = payload['id'];
    final supplierId = payload['supplier_id'];
    final invoice = payload['invoice_number'];
    final total = payload['total_cost_paise'];
    final receivedAt = payload['received_at_utc_ms'];
    final rawItems = payload['items'];
    if (purchaseId is! String || purchaseId.isEmpty ||
        purchaseId != event['entity_id'] ||
        supplierId is! String || supplierId.isEmpty ||
        invoice is! String || invoice.trim().isEmpty || invoice.length > 80 ||
        total is! int || total < 0 ||
        receivedAt is! int || receivedAt <= 0 ||
        rawItems is! List || rawItems.isEmpty || rawItems.length > 100) {
      throw const FormatException('Purchase sync payload is missing valid required fields.');
    }
    // Supplier events may arrive after their purchase when timestamps tie.
    // Keep the receipt pending rather than permanently rejecting valid data.
    final suppliers = await txn.query('suppliers',
      where: 'id = ?', whereArgs: [supplierId], limit: 1);
    if (suppliers.isEmpty) return false;

    final seenSkus = <String>{};
    final seenIds = <String>{};
    var computedTotal = 0;
    final resolvedItems = <Map<String, Object?>>[];
    for (final raw in rawItems) {
      if (raw is! Map<String, dynamic>) {
        throw const FormatException('Purchase line must be an object.');
      }
      final lineId = raw['id'];
      final sku = raw['sku'];
      final itemName = raw['name'];
      final quantity = raw['quantity_milli'];
      final unitCost = raw['unit_cost_paise'];
      final lineTotal = raw['line_total_paise'];
      if (lineId is! String || lineId.isEmpty ||
          sku is! String || sku.isEmpty || sku != sku.trim().toUpperCase() ||
          itemName is! String || itemName.trim().isEmpty || itemName.length > 200 ||
          quantity is! int || quantity <= 0 || quantity > 1000000000 ||
          unitCost is! int || unitCost < 0 || unitCost > 1000000000 ||
          lineTotal is! int || lineTotal < 0 ||
          !seenSkus.add(sku) || !seenIds.add(lineId)) {
        throw const FormatException('Purchase line contains invalid or duplicate values.');
      }
      if (lineTotal != (quantity * unitCost + 500) ~/ 1000) {
        throw const FormatException('Purchase line total does not match quantity and unit cost.');
      }
      computedTotal += lineTotal;
      final matches = await txn.query('menu_items',
        where: 'UPPER(sku) = ?', whereArgs: [sku], limit: 2);
      if (matches.length != 1 || matches.single['inventory_enabled'] != 1) {
        throw StateError(matches.isEmpty
          ? 'No master inventory item has the shared SKU.'
          : 'The shared SKU is ambiguous or inventory is disabled on the master.');
      }
      resolvedItems.add({
        'id': lineId, 'menu_item_id': matches.single['id'],
        'sku': sku, 'name': itemName.trim(),
        'quantity': quantity, 'unit_cost': unitCost,
        'line_total': lineTotal,
      });
    }
    if (computedTotal != total) {
      throw const FormatException('Purchase total does not equal the sum of its lines.');
    }
    final prior = await txn.query('purchases',
      where: 'id = ?', whereArgs: [purchaseId], limit: 1);
    if (prior.isNotEmpty) {
      final existing = prior.single;
      if (existing['supplier_id'] != supplierId ||
          existing['invoice_number'] != invoice.trim() ||
          existing['total_cost_paise'] != total ||
          existing['received_at_utc_ms'] != receivedAt) {
        throw StateError('Incoming purchase conflicts with an existing master purchase.');
      }
      final existingLines = await txn.query('purchase_items',
        where: 'purchase_id = ?', whereArgs: [purchaseId]);
      final sameLines = existingLines.length == resolvedItems.length &&
          resolvedItems.every((line) => existingLines.any((existingLine) =>
            existingLine['sku_snapshot'] == line['sku'] &&
            existingLine['quantity_milli'] == line['quantity'] &&
            existingLine['unit_cost_paise'] == line['unit_cost'] &&
            existingLine['line_total_paise'] == line['line_total']));
      if (!sameLines) {
        throw StateError('Incoming purchase lines conflict with the existing master purchase.');
      }
      return true;
    }
    final duplicateInvoice = await txn.query('purchases', columns: ['id'],
      where: 'supplier_id = ? AND invoice_number = ? COLLATE NOCASE',
      whereArgs: [supplierId, invoice.trim()], limit: 1);
    if (duplicateInvoice.isNotEmpty) {
      throw StateError('This supplier invoice already exists on the master device.');
    }
    await txn.insert('purchases', {
      'id': purchaseId, 'supplier_id': supplierId,
      'invoice_number': invoice.trim(), 'total_cost_paise': total,
      'idempotency_key': 'sync:$sourceDeviceId:$sourceEventKey',
      'received_by_user_id': null, 'received_at_utc_ms': receivedAt,
    });
    for (final line in resolvedItems) {
      await txn.insert('purchase_items', {
        'id': '$sourceDeviceId:${line['id']}',
        'purchase_id': purchaseId,
        'menu_item_id': line['menu_item_id'],
        'sku_snapshot': line['sku'],
        'item_name_snapshot': line['name'],
        'quantity_milli': line['quantity'],
        'unit_cost_paise': line['unit_cost'],
        'line_total_paise': line['line_total'],
      });
    }
    await txn.insert('audit_logs', {
      'id': _id(), 'actor_user_id': null,
      'action': 'terminal_purchase_synced',
      'entity_type': 'purchase', 'entity_id': purchaseId,
      'details_json': jsonEncode({
        'source_device_id': event['source_device_id'],
        'invoice_number': invoice.trim(),
        'supplier_id': supplierId,
        'line_count': resolvedItems.length,
        'total_cost_paise': total,
      }),
      'created_at_utc_ms': DateTime.now().toUtc().millisecondsSinceEpoch,
    });
    return true;
  }

  /// Applies an ingredient ledger delta from one authenticated terminal.
  /// The master computes its own balance; the terminal's stock_after value is
  /// intentionally ignored. Source-device namespacing makes keys globally unique.
  Future<void> _applyIngredientMovement(
    Transaction txn,
    Map<String, Object?> event,
    Map<String, dynamic> payload,
  ) async {
    final sourceDeviceId = event['source_device_id'] as String;
    final movementId = event['entity_id'];
    final ingredientId = payload['ingredient_id'];
    final movementType = payload['movement_type'];
    final delta = payload['quantity_delta_milli'];
    final incomingKey = payload['idempotency_key'];
    final reason = payload['reason'];
    final createdAt = payload['created_at_utc_ms'];
    final referenceId = payload['reference_id'];

    if (movementId is! String || movementId.isEmpty ||
        incomingKey is! String || incomingKey.isEmpty || incomingKey != movementId ||
        ingredientId is! String || ingredientId.isEmpty ||
        movementType is! String ||
        !const {'restock', 'adjustment', 'recipe_sale', 'recipe_sale_void'}.contains(movementType) ||
        delta is! int || delta == 0 ||
        reason is! String || reason.trim().isEmpty || reason.length > 500 ||
        createdAt is! int || createdAt <= 0) {
      throw const FormatException('Ingredient movement payload is missing valid required fields.');
    }
    if (movementType == 'restock' && delta <= 0) {
      throw const FormatException('An ingredient restock must add a positive quantity.');
    }
    if (movementType == 'recipe_sale' && delta >= 0) {
      throw const FormatException('A recipe sale must remove ingredient stock.');
    }
    if (movementType == 'recipe_sale_void' && delta <= 0) {
      throw const FormatException('A recipe sale void must restore ingredient stock.');
    }
    if ((movementType == 'recipe_sale' || movementType == 'recipe_sale_void') &&
        (referenceId is! String || referenceId.isEmpty)) {
      throw const FormatException('Recipe sale movements must reference their source order.');
    }
    if (movementType == 'adjustment' && referenceId != null && referenceId is! String) {
      throw const FormatException('Ingredient adjustment reference is invalid.');
    }

    final masterKey = 'sync:$sourceDeviceId:$incomingKey';
    final prior = await txn.query('ingredient_movements',
      where: 'idempotency_key = ?', whereArgs: [masterKey], limit: 1);
    if (prior.isNotEmpty) {
      final row = prior.single;
      if (row['ingredient_id'] != ingredientId ||
          row['movement_type'] != movementType ||
          row['quantity_delta_milli'] != delta ||
          row['reason'] != reason.trim() ||
          row['reference_id'] != (referenceId is String
              ? '$sourceDeviceId:$referenceId'
              : null)) {
        throw StateError('Incoming ingredient movement conflicts with an existing master movement.');
      }
      return;
    }

    final ingredients = await txn.query('ingredients',
      columns: ['stock_quantity_milli', 'is_active'],
      where: 'id = ?', whereArgs: [ingredientId], limit: 1);
    if (ingredients.isEmpty) {
      throw const SyncDependencyPending('Waiting for the master ingredient catalogue entry.');
    }
    if (ingredients.single['is_active'] != 1) {
      throw StateError('Ingredient is inactive on the master and cannot accept stock movements.');
    }
    if (movementType == 'recipe_sale' || movementType == 'recipe_sale_void') {
      final order = await _orderForSource(txn, referenceId as String, sourceDeviceId, cloudSource: event['source_kind'] == 'cloud');
      if (movementType == 'recipe_sale' &&
          (order['status'] == 'cancelled' || order['status'] == 'completed' ||
           order['payment_status'] == 'refunded')) {
        throw StateError('Ingredient sale cannot be applied to a closed order.');
      }
      if (movementType == 'recipe_sale_void') {
        if (order['status'] != 'cancelled') {
          throw const SyncDependencyPending('Waiting for source order cancellation before restoring ingredient stock.');
        }
        final originalKey = 'sync:$sourceDeviceId:recipe-sale:$referenceId:$ingredientId';
        final original = await txn.query('ingredient_movements',
          where: 'idempotency_key = ?', whereArgs: [originalKey], limit: 1);
        if (original.isEmpty) return;
        if (original.single['movement_type'] != 'recipe_sale' ||
            original.single['quantity_delta_milli'] != -delta ||
            original.single['ingredient_id'] != ingredientId) {
          throw StateError('Ingredient restoration must exactly reverse the synchronized sale.');
        }
      }
    }

    final current = ingredients.single['stock_quantity_milli'] as int;
    final updated = current + delta;
    if (updated < 0) throw StateError('Ingredient movement would make master stock negative.');
    final now = DateTime.now().toUtc().millisecondsSinceEpoch;
    await txn.update('ingredients', {
      'stock_quantity_milli': updated, 'updated_at_utc_ms': now,
    }, where: 'id = ?', whereArgs: [ingredientId]);
    await txn.insert('ingredient_movements', {
      'id': _id(), 'ingredient_id': ingredientId, 'movement_type': movementType,
      'quantity_delta_milli': delta, 'stock_after_milli': updated,
      'reference_id': referenceId is String ? '$sourceDeviceId:$referenceId' : null,
      'idempotency_key': masterKey, 'reason': reason.trim(),
      'actor_user_id': null, 'created_at_utc_ms': now,
    });
    await txn.insert('audit_logs', {
      'id': _id(), 'actor_user_id': null,
      'action': 'terminal_ingredient_movement_synced',
      'entity_type': 'ingredient', 'entity_id': ingredientId,
      'details_json': jsonEncode({
        'source_device_id': sourceDeviceId, 'source_idempotency_key': incomingKey,
        'movement_type': movementType, 'quantity_delta_milli': delta,
        'stock_after_milli': updated, 'reason': reason.trim(),
        'source_created_at_utc_ms': createdAt, 'reference_id': referenceId,
      }),
      'created_at_utc_ms': now,
    });
  }

  Future<void> _applyStockMovement(
    Transaction txn,
    Map<String, Object?> event,
    Map<String, dynamic> payload,
  ) async {
    final sourceDeviceId = event['source_device_id'] as String;
    final eventId = event['entity_id'];
    final sku = payload['sku'];
    final movementType = payload['movement_type'];
    final delta = payload['quantity_delta_milli'];
    final incomingKey = payload['idempotency_key'];
    final reason = payload['reason'];
    final sourceCreatedAt = payload['created_at_utc_ms'];

    if (eventId is! String || eventId.isEmpty ||
        incomingKey is! String || incomingKey.isEmpty ||
        incomingKey != eventId ||
        sku is! String || sku.trim().isEmpty ||
        sku != sku.trim().toUpperCase() ||
        movementType is! String ||
        delta is! int || delta == 0 ||
        reason is! String || reason.trim().isEmpty || reason.length > 500 ||
        sourceCreatedAt is! int || sourceCreatedAt <= 0) {
      throw const FormatException('Stock movement payload is missing valid required fields.');
    }

    // Opening balances are not additive events: several terminals may each
    // have copied the same opening quantity.
    if (!['restock', 'adjustment', 'sale', 'sale_void'].contains(movementType)) {
      throw const FormatException('Unsupported stock movement type.');
    }
    if (movementType == 'restock' && delta <= 0) {
      throw const FormatException('A restock must add a positive quantity.');
    }
    if (movementType == 'sale' && delta >= 0) {
      throw const FormatException('A sale must remove a positive quantity from stock.');
    }
    if (movementType == 'sale_void' && delta <= 0) {
      throw const FormatException('A sale void must restore a positive quantity.');
    }
    final referenceId = payload['reference_id'];
    if ((movementType == 'sale' || movementType == 'sale_void') &&
        (referenceId is! String || referenceId.isEmpty ||
            !incomingKey.startsWith(
              movementType == 'sale' ? 'sale:$referenceId:' : 'sale-void:$referenceId:'))) {
      throw const FormatException('Sale stock movement must reference its source order.');
    }

    final masterKey = 'sync:$sourceDeviceId:$incomingKey';
    final prior = await txn.query('stock_movements',
      where: 'idempotency_key = ?', whereArgs: [masterKey], limit: 1);
    if (prior.isNotEmpty) {
      final row = prior.single;
      final priorAuditRows = await txn.query(
        'audit_logs',
        columns: ['details_json'],
        where: "action = ? AND entity_id = ?",
        whereArgs: ['terminal_stock_movement_synced', row['menu_item_id']],
      );
      Map<String, dynamic>? priorDetails;
      for (final audit in priorAuditRows) {
        final decoded = jsonDecode(audit['details_json'] as String);
        if (decoded is Map<String, dynamic> &&
            decoded['source_device_id'] == sourceDeviceId &&
            decoded['source_idempotency_key'] == incomingKey) {
          priorDetails = decoded;
          break;
        }
      }
      if (row['movement_type'] != movementType ||
          row['quantity_delta_milli'] != delta ||
          row['reason'] != reason.trim() ||
          priorDetails == null ||
          priorDetails['sku'] != sku) {
        throw StateError('Incoming stock movement conflicts with an existing master movement.');
      }
      return;
    }

    final matches = await txn.query('menu_items',
      where: 'UPPER(sku) = ?', whereArgs: [sku], limit: 2);
    if (matches.length != 1) {
      throw StateError(matches.isEmpty
          ? 'No master menu item has the shared SKU $sku.'
          : 'The shared SKU $sku is ambiguous on the master device.');
    }
    final item = matches.single;
    if (item['inventory_enabled'] != 1) {
      throw StateError('Inventory tracking is not enabled for master item $sku.');
    }

    if (movementType == 'sale' || movementType == 'sale_void') {
      final order = await _orderForSource(txn, referenceId as String, sourceDeviceId, cloudSource: event['source_kind'] == 'cloud');
      if (movementType == 'sale') {
        if (order['status'] == 'cancelled' || order['status'] == 'completed' ||
            order['payment_status'] == 'refunded') {
          throw StateError('Sale stock movement cannot be applied to a closed order.');
        }
        final itemRows = await txn.query('order_items',
          columns: ['quantity_milli'],
          where: 'order_id = ? AND sku_snapshot = ?',
          whereArgs: [referenceId, sku]);
        if (itemRows.isEmpty) {
          throw StateError('Sale SKU $sku is not present in the synchronized order snapshot.');
        }
        final orderedQuantity = itemRows.fold<int>(
          0, (sum, row) => sum + (row['quantity_milli'] as int));
        final priorSales = await txn.query('audit_logs',
          columns: ['details_json'],
          where: "action = ? AND entity_id = ?",
          whereArgs: ['terminal_stock_movement_synced', item['id']]);
        var alreadyDeducted = 0;
        for (final audit in priorSales) {
          final details = jsonDecode(audit['details_json'] as String);
          if (details is Map<String, dynamic> &&
              details['source_device_id'] == sourceDeviceId &&
              details['order_id'] == referenceId &&
              details['sku'] == sku &&
              details['movement_type'] == 'sale') {
            alreadyDeducted += -(details['quantity_delta_milli'] as int);
          }
        }
        if (-delta > orderedQuantity - alreadyDeducted) {
          throw StateError('Sale stock quantity exceeds the remaining quantity in the order snapshot.');
        }
      } else {
        if (order['status'] != 'cancelled') {
          throw const SyncDependencyPending('Waiting for the source order cancellation before restoring sale stock.');
        }
        final localItemId = incomingKey.substring('sale-void:$referenceId:'.length);
        if (localItemId.isEmpty) {
          throw const FormatException('Sale void idempotency key is invalid.');
        }
        final originalSale = await txn.query('stock_movements',
          where: 'idempotency_key = ?',
          whereArgs: ['sync:$sourceDeviceId:sale:$referenceId:$localItemId'],
          limit: 1);
        // If the original sale never reached the master, the cancelled
        // order must not add stock here. A late sale event will be rejected
        // against the cancelled order, leaving the master's quantity correct.
        if (originalSale.isEmpty) return;
        if (originalSale.single['movement_type'] != 'sale' ||
            originalSale.single['menu_item_id'] != item['id'] ||
            originalSale.single['quantity_delta_milli'] != -delta) {
          throw StateError('Sale void must exactly reverse a previously synchronized sale movement.');
        }
      }
    }

    final current = item['stock_quantity_milli'] as int;
    final updated = current + delta;
    if (updated < 0) {
      throw StateError('Stock movement would make master inventory negative.');
    }
    final now = DateTime.now().toUtc().millisecondsSinceEpoch;
    await txn.update('menu_items', {
      'stock_quantity_milli': updated,
      'updated_at_utc_ms': now,
    }, where: 'id = ?', whereArgs: [item['id']]);
    await txn.insert('stock_movements', {
      'id': _id(),
      'menu_item_id': item['id'],
      'movement_type': movementType,
      'quantity_delta_milli': delta,
      'stock_after_milli': updated,
      'reference_id': '$sourceDeviceId:$incomingKey',
      'idempotency_key': masterKey,
      'reason': reason.trim(),
      'actor_user_id': null,
      'created_at_utc_ms': now,
    });
    await txn.insert('audit_logs', {
      'id': _id(),
      'actor_user_id': null,
      'action': 'terminal_stock_movement_synced',
      'entity_type': 'menu_item',
      'entity_id': item['id'],
      'details_json': jsonEncode({
        'source_device_id': sourceDeviceId,
        'sku': sku,
        'movement_type': movementType,
        'quantity_delta_milli': delta,
        'stock_after_milli': updated,
        'reason': reason.trim(),
        'source_idempotency_key': incomingKey,
        'order_id': (movementType == 'sale' || movementType == 'sale_void') ? referenceId : null,
        'source_created_at_utc_ms': sourceCreatedAt,
      }),
      'created_at_utc_ms': now,
    });
  }

  Future<void> _applyReceiptPrint(
    Transaction txn,
    Map<String, Object?> event,
    Map<String, dynamic> payload,
  ) async {
    final sourceDeviceId = event['source_device_id'] as String;
    final id = payload['id'];
    final orderId = payload['order_id'];
    final billId = payload['bill_id'];
    final format = payload['format'];
    final sourceKey = payload['idempotency_key'];
    final createdAt = payload['created_at_utc_ms'];
    final printedBy = payload['printed_by_user_id'];
    if (id is! String || id.isEmpty || id != event['entity_id'] ||
        orderId is! String || orderId.isEmpty ||
        (billId != null && (billId is! String || billId.isEmpty)) ||
        !['pdf', 'thermal'].contains(format) ||
        sourceKey is! String || sourceKey.isEmpty ||
        createdAt is! int || createdAt <= 0 ||
        (printedBy != null && (printedBy is! String || printedBy.isEmpty))) {
      throw const FormatException('Receipt print payload is missing valid required fields.');
    }
    await _orderForSource(txn, orderId, sourceDeviceId, cloudSource: event['source_kind'] == 'cloud');
    if (billId != null) {
      final bills = await txn.query('split_bills', columns: ['id'],
        where: 'id = ? AND order_id = ?', whereArgs: [billId, orderId], limit: 1);
      if (bills.isEmpty) {
        throw const SyncDependencyPending('Waiting for the split bill before applying receipt print history.');
      }
    }
    final masterKey = 'sync:$sourceDeviceId:$sourceKey';
    final existing = await txn.query('receipt_prints',
      where: 'idempotency_key = ?', whereArgs: [masterKey], limit: 1);
    if (existing.isNotEmpty) {
      final row = existing.single;
      if (row['order_id'] != orderId || row['bill_id'] != billId ||
          row['format'] != format || row['created_at_utc_ms'] != createdAt) {
        throw StateError('Incoming receipt print conflicts with an existing receipt history entry.');
      }
      return;
    }
    final now = DateTime.now().toUtc().millisecondsSinceEpoch;
    await txn.insert('receipt_prints', {
      'id': _id(),
      'order_id': orderId,
      'bill_id': billId,
      'format': format,
      'idempotency_key': masterKey,
      'printed_by_user_id': null,
      'created_at_utc_ms': createdAt,
    });
    await txn.insert('audit_logs', {
      'id': _id(),
      'actor_user_id': null,
      'action': 'terminal_receipt_print_synced',
      'entity_type': 'receipt_print',
      'entity_id': id,
      'details_json': jsonEncode({
        'source_device_id': sourceDeviceId,
        'source_receipt_id': id,
        'source_idempotency_key': sourceKey,
        'order_id': orderId,
        'bill_id': billId,
        'format': format,
        'printed_by_user_id': printedBy,
        'source_created_at_utc_ms': createdAt,
      }),
      'created_at_utc_ms': now,
    });
  }

  Future<void> _applyOrderLifecycle(
    Transaction txn,
    Map<String, Object?> event,
    Map<String, dynamic> payload,
  ) async {
    final sourceDeviceId = event['source_device_id'] as String;
    final orderId = payload['id'];
    final status = payload['status'];
    final updatedAt = payload['updated_at_utc_ms'];

    if (orderId is! String || orderId.isEmpty ||
        orderId != event['entity_id'] ||
        !['placed', 'preparing', 'ready', 'served', 'completed', 'cancelled'].contains(status) ||
        updatedAt is! int || updatedAt <= 0 ||
        payload.keys.any((key) =>
            !['id', 'status', 'updated_at_utc_ms'].contains(key))) {
      throw const FormatException('Order lifecycle payload is missing valid required fields.');
    }

    final order = await _orderForSource(txn, orderId, sourceDeviceId, cloudSource: event['source_kind'] == 'cloud');
    final current = order['status'] as String;
    if (current == status) return;

    if (status == 'completed') {
      if (current != 'served' || order['payment_status'] != 'paid') {
        throw StateError('An order can be completed only after it is served and fully paid.');
      }
    } else if (status == 'cancelled') {
      if (current == 'served' || current == 'completed' ||
          current == 'cancelled' || order['payment_status'] != 'unpaid') {
        throw StateError('An order cannot be cancelled in its current state.');
      }
    } else {
      const progression = {
        'placed': 0, 'preparing': 1, 'ready': 2, 'served': 3,
      };
      final currentRank = progression[current];
      final nextRank = progression[status as String];
      if (currentRank == null || nextRank == null || nextRank < currentRank ||
          (nextRank > currentRank + 1 && current != 'placed')) {
        throw StateError('Order cannot move from $current to $status.');
      }
    }

    final now = DateTime.now().toUtc().millisecondsSinceEpoch;
    await txn.update('orders', {
      'status': status,
      'updated_at_utc_ms': now,
      'synced_at_utc_ms': now,
    }, where: 'id = ?', whereArgs: [orderId]);
    await txn.insert('audit_logs', {
      'id': _id(),
      'actor_user_id': null,
      'action': 'terminal_order_status_synced',
      'entity_type': 'order',
      'entity_id': orderId,
      'details_json': jsonEncode({
        'source_device_id': sourceDeviceId,
        'from': current,
        'to': status,
        'source_updated_at_utc_ms': updatedAt,
      }),
      'created_at_utc_ms': now,
    });
  }

  Future<void> _applyOrder(
    Transaction txn,
    Map<String, Object?> event,
    Map<String, dynamic> payload,
  ) async {
    if (!payload.containsKey('items')) {
      if (payload.containsKey('payment_status')) {
        await _applyOrderPaymentStatus(txn, event, payload);
      } else {
        await _applyOrderLifecycle(txn, event, payload);
      }
      return;
    }

    final sourceDeviceId = event['source_device_id'] as String;
    final orderId = payload['id'];
    final orderNumber = payload['order_number'];
    final orderType = payload['order_type'];
    final sourceTableId = payload['table_id'];
    final customerName = payload['customer_name'];
    final customerPhone = payload['customer_phone'];
    final orderNotes = payload['notes'];
    final subtotal = payload['subtotal_paise'];
    final discount = payload['discount_paise'] ?? 0;
    final serviceCharge = payload['service_charge_paise'] ?? 0;
    final tax = payload['tax_paise'];
    final total = payload['total_paise'];
    final createdAt = payload['created_at_utc_ms'];
    final rawItems = payload['items'];

    if (orderId is! String || orderId.isEmpty ||
        orderId != event['entity_id'] ||
        orderNumber is! String || orderNumber.isEmpty ||
        !['dine_in', 'takeaway', 'delivery'].contains(orderType) ||
        (sourceTableId != null && (sourceTableId is! String || sourceTableId.isEmpty)) ||
        (customerName != null && customerName is! String) ||
        (customerPhone != null && customerPhone is! String) ||
        (orderNotes != null && orderNotes is! String) ||
        subtotal is! int || subtotal < 0 ||
        discount is! int || discount < 0 || discount > subtotal ||
        serviceCharge is! int || serviceCharge < 0 ||
        tax is! int || tax < 0 ||
        total is! int || total != subtotal - discount + tax + serviceCharge ||
        createdAt is! int || createdAt <= 0 ||
        rawItems is! List || rawItems.isEmpty || rawItems.length > 200) {
      throw const FormatException('Order payload is missing valid required fields.');
    }

    final itemRows = <Map<String, Object?>>[];
    for (final raw in rawItems) {
      if (raw is! Map<String, dynamic>) {
        throw const FormatException('Order item must be an object.');
      }
      final id = raw['id'];
      final name = raw['item_name_snapshot'];
      final quantity = raw['quantity_milli'];
      final unitPrice = raw['unit_price_paise'];
      final taxRate = raw['tax_rate_basis_points'];
      final discount = raw['discount_paise'];
      final lineTotal = raw['line_total_paise'];
      final itemCreatedAt = raw['created_at_utc_ms'];
      final skuSnapshot = raw['sku_snapshot'];
      if (skuSnapshot != null &&
          (skuSnapshot is! String || skuSnapshot.isEmpty ||
              skuSnapshot != skuSnapshot.trim().toUpperCase())) {
        throw const FormatException('Order contains an invalid SKU snapshot.');
      }
      if (id is! String || id.isEmpty || name is! String || name.isEmpty ||
          quantity is! int || quantity <= 0 ||
          unitPrice is! int || unitPrice < 0 ||
          taxRate is! int || taxRate < 0 || taxRate > 10000 ||
          discount is! int || discount < 0 ||
          lineTotal is! int || lineTotal < 0 ||
          itemCreatedAt is! int || itemCreatedAt <= 0) {
        throw const FormatException('Order contains an invalid item snapshot.');
      }
      final rawModifiers = raw['modifiers'] ?? const [];
      if (rawModifiers is! List || rawModifiers.length > 50) {
        throw const FormatException('Order modifier snapshot must be a list of at most 50 entries.');
      }
      final modifierRows = <Map<String, Object?>>[];
      for (final modifier in rawModifiers) {
        if (modifier is! Map<String, dynamic> ||
            modifier['group_name_snapshot'] is! String ||
            (modifier['group_name_snapshot'] as String).trim().isEmpty ||
            modifier['option_name_snapshot'] is! String ||
            (modifier['option_name_snapshot'] as String).trim().isEmpty ||
            !['variant', 'addon'].contains(modifier['modifier_type']) ||
            modifier['unit_price_delta_paise'] is! int ||
            (modifier['unit_price_delta_paise'] as int) < 0 ||
            modifier['quantity_milli'] is! int ||
            (modifier['quantity_milli'] as int) <= 0 ||
            modifier['created_at_utc_ms'] is! int) {
          throw const FormatException('Order contains an invalid modifier snapshot.');
        }
        modifierRows.add({
          'source_option_id': modifier['source_option_id'] is String ? modifier['source_option_id'] : null,
          'group_name_snapshot': modifier['group_name_snapshot'],
          'option_name_snapshot': modifier['option_name_snapshot'],
          'modifier_type': modifier['modifier_type'],
          'unit_price_delta_paise': modifier['unit_price_delta_paise'],
          'quantity_milli': modifier['quantity_milli'],
          'created_at_utc_ms': modifier['created_at_utc_ms'],
        });
      }
      itemRows.add({
        '_modifiers': modifierRows,
        'id': id,
        'order_id': orderId,
        // Menu catalogue IDs are device-local. Preserve the immutable name,
        // quantity and price snapshot; link to a master menu row only if it exists.
        'menu_item_id': null,
        'sku_snapshot': skuSnapshot,
        'item_name_snapshot': name,
        'quantity_milli': quantity,
        'unit_price_paise': unitPrice,
        'tax_rate_basis_points': taxRate,
        'discount_paise': discount,
        'line_total_paise': lineTotal,
        'notes': raw['notes'] is String ? raw['notes'] as String : null,
        'created_at_utc_ms': itemCreatedAt,
      });
    }

    final existing = await txn.query('orders',
      where: 'id = ? OR idempotency_key = ?',
      whereArgs: [orderId, 'sync:$sourceDeviceId:$orderId'], limit: 1);
    if (existing.isNotEmpty) {
      final row = existing.single;
      final sameOrder = row['id'] == orderId &&
          row['order_number'] == orderNumber &&
          row['order_type'] == orderType &&
          row['customer_name'] == customerName &&
          row['customer_phone'] == customerPhone &&
          row['notes'] == orderNotes &&
          row['subtotal_paise'] == subtotal &&
          row['discount_paise'] == discount &&
          row['service_charge_paise'] == serviceCharge &&
          row['tax_paise'] == tax &&
          row['total_paise'] == total &&
          row['created_at_utc_ms'] == createdAt &&
          row['device_id'] == sourceDeviceId &&
          row['idempotency_key'] == 'sync:$sourceDeviceId:$orderId';
      final priorItems = await txn.query(
        'order_items',
        where: 'order_id = ?',
        whereArgs: [orderId],
      );
      const snapshotFields = [
        'id', 'sku_snapshot', 'item_name_snapshot', 'quantity_milli',
        'unit_price_paise', 'tax_rate_basis_points', 'discount_paise',
        'line_total_paise', 'notes', 'created_at_utc_ms',
      ];
      final priorById = {
        for (final item in priorItems) item['id'] as String: item,
      };
      var sameItems = priorItems.length == itemRows.length;
      for (final incoming in itemRows) {
        final priorItem = priorById[incoming['id']];
        if (priorItem == null || snapshotFields.any((field) => priorItem[field] != incoming[field])) {
          sameItems = false;
          break;
        }
        final priorModifiers = await txn.query('order_item_modifiers',
          where: 'order_item_id = ?', whereArgs: [incoming['id']],
          orderBy: 'group_name_snapshot, option_name_snapshot');
        final incomingModifiers = List<Map<String, Object?>>.from(incoming['_modifiers'] as List)
          ..sort((a, b) => ('${a['group_name_snapshot']}:${a['option_name_snapshot']}').compareTo(
            '${b['group_name_snapshot']}:${b['option_name_snapshot']}'));
        final normalizedPrior = priorModifiers.map((m) => {
          'source_option_id': m['source_option_id'],
          'group_name_snapshot': m['group_name_snapshot'],
          'option_name_snapshot': m['option_name_snapshot'],
          'modifier_type': m['modifier_type'],
          'unit_price_delta_paise': m['unit_price_delta_paise'],
          'quantity_milli': m['quantity_milli'],
          'created_at_utc_ms': m['created_at_utc_ms'],
        }).toList();
        if (jsonEncode(normalizedPrior) != jsonEncode(incomingModifiers)) {
          sameItems = false;
          break;
        }
      }
      if (!sameOrder || !sameItems) {
        throw StateError(
          'Incoming order conflicts with an existing master order or source terminal.',
        );
      }
      return;
    }

    final now = DateTime.now().toUtc().millisecondsSinceEpoch;
    final localTable = sourceTableId is String
        ? await txn.query('dining_tables', columns: ['id'],
            where: 'id = ?', whereArgs: [sourceTableId], limit: 1)
        : <Map<String, Object?>>[];
    await txn.insert('orders', {
      'id': orderId,
      'order_number': orderNumber,
      'order_type': orderType,
      // Preserve a table assignment only when the same stable table identity
      // exists locally; never attach an unrelated table by name or position.
      'table_id': localTable.isEmpty ? null : sourceTableId,
      'customer_name': customerName,
      'customer_phone': customerPhone,
      'status': 'placed',
      'payment_status': 'unpaid',
      'subtotal_paise': subtotal,
      'discount_paise': discount,
      'service_charge_paise': serviceCharge,
      'tax_paise': tax,
      'total_paise': total,
      'notes': orderNotes,
      'idempotency_key': 'sync:$sourceDeviceId:$orderId',
      'device_id': sourceDeviceId,
      'created_by_user_id': null,
      'created_at_utc_ms': createdAt,
      'updated_at_utc_ms': now,
      'synced_at_utc_ms': now,
    });
    for (final item in itemRows) {
      final modifierRows = List<Map<String, Object?>>.from(item.remove('_modifiers') as List);
      await txn.insert('order_items', item);
      for (final modifier in modifierRows) {
        await txn.insert('order_item_modifiers', {
          'id': _id(), 'order_item_id': item['id'], ...modifier,
        });
      }
    }

    // Rebuild the same station-specific KOT split on the master using the
    // immutable SKU snapshot. Catalogue IDs are terminal-local, but SKU is shared.
    final defaultRows = await txn.query('kitchen_stations',
      columns: ['id', 'name'], where: 'name = ? COLLATE NOCASE AND is_active = 1',
      whereArgs: ['Main Kitchen'], limit: 1);
    if (defaultRows.isEmpty) {
      throw const SyncDependencyPending('The master Main Kitchen station is not configured.');
    }
    final grouped = <String, List<Map<String, Object?>>>{};
    final stationNames = <String, String>{};
    for (final item in itemRows) {
      final sku = item['sku_snapshot'] as String?;
      final stationRows = sku == null ? <Map<String, Object?>>[] : await txn.rawQuery('''
        SELECT s.id, s.name FROM menu_items m
        JOIN menu_item_kitchen_stations ms ON ms.menu_item_id = m.id
        JOIN kitchen_stations s ON s.id = ms.station_id
        WHERE m.sku = ? AND s.is_active = 1 LIMIT 1
      ''', [sku]);
      if (sku != null && stationRows.isEmpty) {
        final pendingRoutes = await txn.query('sync_inbox',
          columns: ['payload_json'],
          where: "entity_type = 'menu_item_kitchen_station' AND status = 'received'");
        final routePending = pendingRoutes.any((row) {
          final route = jsonDecode(row['payload_json'] as String);
          return route is Map<String, dynamic> && route['sku'] == sku;
        });
        if (routePending) {
          throw const SyncDependencyPending('Waiting for the menu item kitchen route before creating its KOT.');
        }
      }
      final station = stationRows.isEmpty ? defaultRows.single : stationRows.single;
      final stationId = station['id'] as String;
      grouped.putIfAbsent(stationId, () => []).add(item);
      stationNames[stationId] = station['name'] as String;
    }
    for (final entry in grouped.entries) {
      final stationId = entry.key;
      final stationName = stationNames[stationId]!;
      final normalizedStationCode = stationName.toUpperCase().replaceAll(RegExp(r'[^A-Z0-9]+'), '');
      final stationCode = normalizedStationCode.length > 8
          ? normalizedStationCode.substring(0, 8) : normalizedStationCode;
      final ticketId = _id();
      final ticketNumber = 'KOT-$orderNumber-${stationCode.isEmpty ? stationId.substring(0, 6).toUpperCase() : stationCode}-${stationId.substring(0, 4).toUpperCase()}';
      await txn.insert('kot_tickets', {
        'id': ticketId, 'order_id': orderId, 'ticket_number': ticketNumber,
        'station_id': stationId, 'status': 'queued',
        'fired_at_utc_ms': now, 'prep_target_minutes': 15,
        'created_at_utc_ms': createdAt, 'updated_at_utc_ms': now,
      });
      for (final item in entry.value) {
        final kotItemId = _id();
        await txn.insert('kot_items', {
          'id': kotItemId, 'kot_ticket_id': ticketId,
          'order_item_id': item['id'],
          'quantity_milli': item['quantity_milli'], 'status': 'queued',
        });
      }
      await txn.insert('kot_ticket_events', {
        'id': _id(), 'kot_ticket_id': ticketId, 'event_type': 'fired',
        'payload_json': jsonEncode({'source_device_id': sourceDeviceId,
          'station_id': stationId, 'station_name': stationName}),
        'idempotency_key': 'sync:$sourceDeviceId:kot-fired:$orderId:$stationId',
        'actor_user_id': null, 'created_at_utc_ms': now,
      });
    }
    await txn.insert('audit_logs', {
      'id': _id(),
      'actor_user_id': null,
      'action': 'terminal_order_synced',
      'entity_type': 'order',
      'entity_id': orderId,
      'details_json': jsonEncode({
        'source_device_id': sourceDeviceId,
        'order_number': orderNumber,
        'total_paise': total,
      }),
      'created_at_utc_ms': now,
    });
  }

  /// Applies only reversible catalogue tombstones. Financial and historical
  /// records are immutable: order/payment/refund deletion must use their
  /// dedicated cancellation, void or refund lifecycle instead.
  Future<void> _applyDelete(
    Transaction txn,
    Map<String, Object?> event,
    Map<String, dynamic> payload,
  ) async {
    final entityId = event['entity_id'];
    final payloadId = payload['id'];
    if (entityId is! String || entityId.isEmpty ||
        (payloadId != null && payloadId != entityId)) {
      throw const FormatException('Sync delete identity does not match its event.');
    }
    final now = DateTime.now().toUtc().millisecondsSinceEpoch;
    switch (event['entity_type']) {
      case 'menu_category':
        await txn.update('categories', {'is_active': 0, 'updated_at_utc_ms': now},
          where: 'id = ?', whereArgs: [entityId]);
        break;
      case 'menu_item':
        await txn.update('menu_items', {'is_available': 0, 'updated_at_utc_ms': now},
          where: 'id = ?', whereArgs: [entityId]);
        break;
      case 'menu_option_group':
        final menuItemId = payload['menu_item_id'];
        if (menuItemId is String && menuItemId.isNotEmpty) {
          await txn.delete('menu_item_modifier_groups',
            where: 'menu_item_id = ? AND group_id = ?',
            whereArgs: [menuItemId, entityId]);
          final remaining = await txn.query('menu_item_modifier_groups',
            columns: ['menu_item_id'], where: 'group_id = ?',
            whereArgs: [entityId], limit: 1);
          if (remaining.isEmpty) {
            await txn.update('menu_modifier_groups', {
              'is_active': 0, 'updated_at_utc_ms': now,
            }, where: 'id = ?', whereArgs: [entityId]);
          }
        } else {
          await txn.update('menu_modifier_groups', {
            'is_active': 0, 'updated_at_utc_ms': now,
          }, where: 'id = ?', whereArgs: [entityId]);
        }
        break;
      case 'menu_item_option':
        await txn.update('menu_modifier_options', {
          'is_available': 0, 'updated_at_utc_ms': now,
        }, where: 'id = ?', whereArgs: [entityId]);
        break;
      case 'dining_table_section':
        await txn.update('dining_table_sections', {
          'is_active': 0, 'updated_at_utc_ms': now,
        }, where: 'id = ?', whereArgs: [entityId]);
        break;
      case 'dining_table':
        await txn.update('dining_tables', {
          'is_active': 0,
        }, where: 'id = ?', whereArgs: [entityId]);
        break;
      case 'kitchen_station':
        await txn.update('kitchen_stations', {
          'is_active': 0, 'updated_at_utc_ms': now,
        }, where: 'id = ?', whereArgs: [entityId]);
        break;
      case 'supplier':
        await txn.update('suppliers', {
          'is_active': 0, 'updated_at_utc_ms': now,
        }, where: 'id = ?', whereArgs: [entityId]);
        break;
      case 'menu_item_kitchen_station':
        await txn.delete('menu_item_kitchen_stations',
          where: 'menu_item_id = ?', whereArgs: [entityId]);
        break;
      default:
        throw FormatException(
          'Delete is not supported for ${event['entity_type']}. Use its business lifecycle action instead.',
        );
    }
  }

  Future<void> _reject(Database db, String id, String reason) async {
    final clean = reason.length > 1000 ? reason.substring(0, 1000) : reason;
    await db.update('sync_inbox', {
      'status': 'rejected',
      'processed_at_utc_ms': DateTime.now().toUtc().millisecondsSinceEpoch,
      'last_error': clean,
    }, where: "id = ? AND status = 'received'", whereArgs: [id]);
  }
}

class InboxProcessResult {
  const InboxProcessResult({required this.processed, required this.rejected});
  final int processed;
  final int rejected;
}
).hasMatch(businessDay) ||
        updatedAt is! int || updatedAt <= 0 ||
        payload.keys.any((key) => ![
          'id', 'order_id', 'kiosk_token', 'outlet_id', 'business_day',
          'updated_at_utc_ms',
        ].contains(key))) {
      throw const FormatException('Kiosk order token event is invalid.');
    }
    final order = await _orderForSource(
      txn, orderId, event['source_device_id'] as String,
      cloudSource: event['source_kind'] == 'cloud',
    );
    final existingToken = order['kiosk_token'];
    if (existingToken != null && existingToken != token) {
      throw StateError('A kiosk order token cannot be reassigned.');
    }
    final now = DateTime.now().toUtc().millisecondsSinceEpoch;
    await txn.update('orders', {
      'kiosk_token': token,
      'kiosk_outlet_id': outletId.trim(),
      'kiosk_business_day': businessDay,
      'source_channel': 'kiosk',
      'updated_at_utc_ms': now,
      'synced_at_utc_ms': now,
    }, where: 'id = ?', whereArgs: [orderId]);
    await txn.insert('audit_logs', {
      'id': _id(),
      'actor_user_id': null,
      'action': 'kiosk_order_token_synced',
      'entity_type': 'order',
      'entity_id': orderId,
      'details_json': jsonEncode({
        'kiosk_token': token,
        'outlet_id': outletId,
        'business_day': businessDay,
        'source_device_id': event['source_device_id'],
        'source_updated_at_utc_ms': updatedAt,
      }),
      'created_at_utc_ms': now,
    });
  }

  Future<void> _applyOrderPaymentStatus(
    Transaction txn,
    Map<String, Object?> event,
    Map<String, dynamic> payload,
  ) async {
    final sourceDeviceId = event['source_device_id'] as String;
    final orderId = payload['id'];
    final paymentStatus = payload['payment_status'];
    final updatedAt = payload['updated_at_utc_ms'];
    if (orderId is! String || orderId.isEmpty ||
        orderId != event['entity_id'] || paymentStatus != 'refunded' ||
        updatedAt is! int || updatedAt <= 0 ||
        payload.keys.any((key) =>
            !['id', 'payment_status', 'updated_at_utc_ms'].contains(key))) {
      throw const FormatException('Order payment-status payload is invalid.');
    }

    final order = await _orderForSource(txn, orderId, sourceDeviceId, cloudSource: event['source_kind'] == 'cloud');
    if (order['payment_status'] == 'refunded') return;

    final payments = await txn.query('payments',
      where: 'order_id = ?', whereArgs: [orderId]);
    final refunds = await txn.rawQuery(
      'SELECT COALESCE(SUM(amount_paise), 0) AS total FROM refunds WHERE order_id = ?',
      [orderId]);
    final paidTotal = payments.fold<int>(
      0, (sum, row) => sum + (row['amount_paise'] as int));
    final allRefunded = payments.isNotEmpty &&
        payments.every((row) => row['status'] == 'refunded') &&
        refunds.single['total'] == paidTotal &&
        paidTotal == order['total_paise'];
    if (!allRefunded) {
      throw const SyncDependencyPending('Waiting for all refund events before marking the order refunded.');
    }

    final now = DateTime.now().toUtc().millisecondsSinceEpoch;
    await txn.update('orders', {
      'payment_status': 'refunded',
      'updated_at_utc_ms': now,
      'synced_at_utc_ms': now,
    }, where: 'id = ?', whereArgs: [orderId]);
    await txn.insert('audit_logs', {
      'id': _id(),
      'actor_user_id': null,
      'action': 'terminal_order_refund_status_synced',
      'entity_type': 'order',
      'entity_id': orderId,
      'details_json': jsonEncode({
        'source_device_id': sourceDeviceId,
        'source_updated_at_utc_ms': updatedAt,
      }),
      'created_at_utc_ms': now,
    });
  }


  int _modifierTimestamp(dynamic value, int fallback) {
    if (value is int && value > 0) return value;
    if (value is String) {
      final parsed = DateTime.tryParse(value);
      if (parsed != null) return parsed.toUtc().millisecondsSinceEpoch;
    }
    return fallback;
  }

  Future<void> _applyMenuOptionGroup(
    Transaction txn, Map<String, Object?> event, Map<String, dynamic> payload,
  ) async {
    final id = payload['id'] ?? event['entity_id'];
    final itemId = payload['menu_item_id'];
    final name = payload['name'];
    final type = payload['option_type'];
    final mode = payload['selection_mode'] ?? 'multiple';
    final min = payload['min_selections'] ?? 0;
    final max = payload['max_selections'] ?? 20;
    final isRequired = payload['is_required'] ?? false;
    final active = payload['is_active'] ?? true;
    final sort = payload['sort_order'] ?? 0;
    if (id is! String || id.isEmpty || id != event['entity_id'] ||
        itemId is! String || itemId.isEmpty ||
        name is! String || name.trim().isEmpty || name.length > 80 ||
        !['variant', 'addon'].contains(type) ||
        !['single', 'multiple'].contains(mode) ||
        min is! int || max is! int || min < 0 || max < 1 || max > 20 || min > max ||
        (isRequired is! bool) || (active is! bool) || sort is! int ||
        (mode == 'single' && max != 1)) {
      throw const FormatException('Web menu option group payload is invalid.');
    }
    final menuRows = await txn.query('menu_items', columns: ['id'],
      where: 'id = ?', whereArgs: [itemId], limit: 1);
    if (menuRows.isEmpty) {
      throw const SyncDependencyPending('Waiting for the menu item before applying its modifier group.');
    }
    final menuItemId = menuRows.single['id'] as String;
    final existing = await txn.query('menu_modifier_groups',
      where: 'id = ?', whereArgs: [id], limit: 1);
    if (existing.isNotEmpty && existing.single['id'] != id) {
      throw StateError('Modifier group identity conflicts with an existing local group.');
    }
    final now = DateTime.now().toUtc().millisecondsSinceEpoch;
    final created = _modifierTimestamp(payload['created_at'], now);
    final updated = _modifierTimestamp(payload['updated_at'], now);
    final selectionMax = max;
    if (existing.isEmpty) {
      await txn.insert('menu_modifier_groups', {
        'id': id, 'name': name.trim(), 'modifier_type': type,
        'selection_min': min, 'selection_max': selectionMax,
        'is_active': active ? 1 : 0,
        'created_at_utc_ms': created, 'updated_at_utc_ms': updated,
      });
    } else {
      if (existing.single['modifier_type'] != type) {
        throw StateError('Modifier group type cannot change across synchronized clients.');
      }
      await txn.update('menu_modifier_groups', {
        'name': name.trim(), 'selection_min': min, 'selection_max': selectionMax,
        'is_active': active ? 1 : 0, 'updated_at_utc_ms': updated,
      }, where: 'id = ?', whereArgs: [id]);
    }
    await txn.insert('menu_item_modifier_groups', {
      'menu_item_id': menuItemId, 'group_id': id, 'sort_order': sort,
    }, conflictAlgorithm: ConflictAlgorithm.replace);
  }

  Future<void> _applyMenuItemOption(
    Transaction txn, Map<String, Object?> event, Map<String, dynamic> payload,
  ) async {
    final id = payload['id'] ?? event['entity_id'];
    final itemId = payload['menu_item_id'];
    final groupId = payload['option_group_id'];
    final name = payload['name'];
    final type = payload['option_type'];
    final price = payload['price_delta_paise'];
    final active = payload['is_active'] ?? true;
    final sort = payload['sort_order'] ?? 0;
    if (id is! String || id.isEmpty || id != event['entity_id'] ||
        itemId is! String || itemId.isEmpty || groupId is! String || groupId.isEmpty ||
        name is! String || name.trim().isEmpty || name.length > 80 ||
        !['variant', 'addon'].contains(type) ||
        price is! int || price < 0 || price > 100000000 ||
        active is! bool || sort is! int) {
      throw const FormatException('Web menu item option payload is invalid.');
    }
    final menuRows = await txn.query('menu_items', columns: ['id'],
      where: 'id = ?', whereArgs: [itemId], limit: 1);
    if (menuRows.isEmpty) {
      throw const SyncDependencyPending('Waiting for the menu item before applying its modifier option.');
    }
    final menuItemId = menuRows.single['id'] as String;
    final groups = await txn.query('menu_modifier_groups',
      where: 'id = ?', whereArgs: [groupId], limit: 1);
    if (groups.isEmpty) {
      throw const SyncDependencyPending('Waiting for the modifier group before applying its option.');
    }
    final assignments = await txn.query('menu_item_modifier_groups',
      where: 'menu_item_id = ? AND group_id = ?',
      whereArgs: [menuItemId, groupId], limit: 1);
    if (assignments.isEmpty) {
      await txn.insert('menu_item_modifier_groups', {
        'menu_item_id': menuItemId, 'group_id': groupId, 'sort_order': 0,
      }, conflictAlgorithm: ConflictAlgorithm.ignore);
    }
    if (groups.single['modifier_type'] != type) {
      throw StateError('Modifier option type does not match its group.');
    }
    final existing = await txn.query('menu_modifier_options',
      where: 'id = ?', whereArgs: [id], limit: 1);
    final now = DateTime.now().toUtc().millisecondsSinceEpoch;
    final created = _modifierTimestamp(payload['created_at'], now);
    final updated = _modifierTimestamp(payload['updated_at'], now);
    if (existing.isEmpty) {
      final duplicate = await txn.query('menu_modifier_options', columns: ['id'],
        where: 'group_id = ? AND name = ? COLLATE NOCASE AND id != ?',
        whereArgs: [groupId, name.trim(), id], limit: 1);
      if (duplicate.isNotEmpty) {
        throw StateError('Modifier option name conflicts with another option in this group.');
      }
      await txn.insert('menu_modifier_options', {
        'id': id, 'group_id': groupId, 'name': name.trim(),
        'price_delta_paise': price, 'is_available': active ? 1 : 0,
        'sort_order': sort, 'created_at_utc_ms': created,
        'updated_at_utc_ms': updated,
      });
    } else {
      if (existing.single['group_id'] != groupId) {
        throw StateError('Modifier option cannot move between groups during synchronization.');
      }
      await txn.update('menu_modifier_options', {
        'name': name.trim(), 'price_delta_paise': price,
        'is_available': active ? 1 : 0, 'sort_order': sort,
        'updated_at_utc_ms': updated,
      }, where: 'id = ?', whereArgs: [id]);
    }
  }

  Future<void> _applyMenuCustomization(
    Transaction txn,
    Map<String, Object?> event,
    Map<String, dynamic> payload,
  ) async {
    final kind = payload['kind'];
    if (kind == 'group') {
      final id = payload['id'];
      final name = payload['name'];
      final type = payload['modifier_type'];
      final min = payload['selection_min'];
      final max = payload['selection_max'];
      final active = payload['is_active'];
      final created = payload['created_at_utc_ms'];
      final updated = payload['updated_at_utc_ms'];
      if (id is! String || id.isEmpty || id != event['entity_id'] ||
          name is! String || name.trim().isEmpty ||
          !['variant', 'addon'].contains(type) || min is! int || max is! int ||
          min < 0 || max < min || max > 50 || (type == 'variant' && max != 1) ||
          active is! int || ![0, 1].contains(active) ||
          created is! int || created <= 0 || updated is! int || updated <= 0) {
        throw const FormatException('Modifier group sync payload is invalid.');
      }
      final existing = await txn.query('menu_modifier_groups',
        where: 'id = ?', whereArgs: [id], limit: 1);
      if (existing.isEmpty) {
        await txn.insert('menu_modifier_groups', {
          'id': id, 'name': name.trim(), 'modifier_type': type,
          'selection_min': min, 'selection_max': max, 'is_active': active,
          'created_at_utc_ms': created, 'updated_at_utc_ms': updated,
        });
      } else {
        await txn.update('menu_modifier_groups', {
          'name': name.trim(), 'modifier_type': type,
          'selection_min': min, 'selection_max': max, 'is_active': active,
          'updated_at_utc_ms': updated,
        }, where: 'id = ?', whereArgs: [id]);
      }
      return;
    }
    if (kind == 'option') {
      final id = payload['id'];
      final groupId = payload['group_id'];
      final name = payload['name'];
      final price = payload['price_delta_paise'];
      final available = payload['is_available'];
      final sort = payload['sort_order'];
      final created = payload['created_at_utc_ms'];
      final updated = payload['updated_at_utc_ms'];
      if (id is! String || id.isEmpty || id != event['entity_id'] ||
          groupId is! String || groupId.isEmpty ||
          name is! String || name.trim().isEmpty || price is! int || price < 0 ||
          available is! int || ![0, 1].contains(available) || sort is! int ||
          created is! int || created <= 0 || updated is! int || updated <= 0) {
        throw const FormatException('Modifier option sync payload is invalid.');
      }
      final group = await txn.query('menu_modifier_groups',
        where: 'id = ?', whereArgs: [groupId], limit: 1);
      if (group.isEmpty) throw const SyncDependencyPending('Waiting for modifier group before applying its option.');
      final existing = await txn.query('menu_modifier_options',
        where: 'id = ?', whereArgs: [id], limit: 1);
      if (existing.isEmpty) {
        await txn.insert('menu_modifier_options', {
          'id': id, 'group_id': groupId, 'name': name.trim(),
          'price_delta_paise': price, 'is_available': available,
          'sort_order': sort, 'created_at_utc_ms': created,
          'updated_at_utc_ms': updated,
        });
      } else {
        await txn.update('menu_modifier_options', {
          'name': name.trim(), 'price_delta_paise': price,
          'is_available': available, 'sort_order': sort,
          'updated_at_utc_ms': updated,
        }, where: 'id = ? AND group_id = ?', whereArgs: [id, groupId]);
      }
      return;
    }
    if (kind == 'assignment') {
      final sku = payload['sku'];
      final groupId = payload['group_id'];
      final assigned = payload['assigned'];
      final sort = payload['sort_order'];
      if (sku is! String || sku.trim().isEmpty || groupId is! String ||
          groupId.isEmpty || assigned is! bool || sort is! int ||
          event['entity_id'] != '${sku.trim()}:$groupId') {
        throw const FormatException('Modifier assignment sync payload is invalid.');
      }
      final groups = await txn.query('menu_modifier_groups',
        columns: ['id'], where: 'id = ?', whereArgs: [groupId], limit: 1);
      if (groups.isEmpty) throw const SyncDependencyPending('Waiting for modifier group before applying its menu assignment.');
      final menu = await txn.query('menu_items', columns: ['id'],
        where: 'sku = ?', whereArgs: [sku.trim()], limit: 1);
      if (menu.isEmpty) throw const SyncDependencyPending('Waiting for shared menu SKU before applying modifier assignment.');
      if (assigned) {
        await txn.insert('menu_item_modifier_groups', {
          'menu_item_id': menu.single['id'], 'group_id': groupId,
          'sort_order': sort,
        }, conflictAlgorithm: ConflictAlgorithm.replace);
      } else {
        await txn.delete('menu_item_modifier_groups',
          where: 'menu_item_id = ? AND group_id = ?',
          whereArgs: [menu.single['id'], groupId]);
      }
      return;
    }
    throw const FormatException('Unsupported menu customization event kind.');
  }

  Future<void> _applySupplier(
    Transaction txn,
    Map<String, Object?> event,
    Map<String, dynamic> payload,
  ) async {
    final supplierId = payload['id'];
    final name = payload['name'];
    final active = payload['is_active'];
    final createdAt = payload['created_at_utc_ms'];
    final updatedAt = payload['updated_at_utc_ms'];
    final phone = payload['phone'];
    final email = payload['email'];
    final gstin = payload['gstin'];
    final address = payload['address'];
    if (supplierId is! String || supplierId.isEmpty ||
        supplierId != event['entity_id'] ||
        name is! String || name.trim().isEmpty || name.length > 120 ||
        active is! bool || createdAt is! int || createdAt <= 0 ||
        updatedAt is! int || updatedAt < createdAt ||
        (phone != null && (phone is! String || phone.length > 40)) ||
        (email != null && (email is! String || email.length > 254 ||
          !RegExp(r'^[^\s@]+@[^\s@]+\.[^\s@]+$').hasMatch(email))) ||
        (gstin != null && (gstin is! String ||
          !RegExp(r'^[0-9A-Z]{15}$').hasMatch(gstin))) ||
        (address != null && (address is! String || address.length > 500))) {
      throw const FormatException('Supplier sync payload is invalid.');
    }
    final existing = await txn.query('suppliers',
      where: 'id = ?', whereArgs: [supplierId], limit: 1);
    if (existing.isNotEmpty) {
      final current = existing.single;
      final currentUpdated = current['updated_at_utc_ms'] as int;
      if (currentUpdated > updatedAt) return;
      if (currentUpdated == updatedAt) {
        final identical = current['name'] == name.trim() &&
            current['phone'] == phone && current['email'] == email &&
            current['gstin'] == gstin && current['address'] == address &&
            current['is_active'] == (active ? 1 : 0);
        if (identical) return;
        throw StateError('Supplier update conflicts with an existing record at the same version.');
      }
      final nameOwner = await txn.query('suppliers', columns: ['id'],
        where: 'name = ? COLLATE NOCASE AND id != ?',
        whereArgs: [name.trim(), supplierId], limit: 1);
      if (nameOwner.isNotEmpty) {
        throw StateError('Another master supplier already uses this name.');
      }
      await txn.update('suppliers', {
        'name': name.trim(), 'phone': phone, 'email': email,
        'gstin': gstin, 'address': address,
        'is_active': active ? 1 : 0,
        'updated_at_utc_ms': updatedAt,
      }, where: 'id = ?', whereArgs: [supplierId]);
    } else {
      final duplicateName = await txn.query('suppliers', columns: ['id'],
        where: 'name = ? COLLATE NOCASE',
        whereArgs: [name.trim()], limit: 1);
      if (duplicateName.isNotEmpty) {
        throw StateError('A different master supplier already uses this name.');
      }
      await txn.insert('suppliers', {
        'id': supplierId, 'name': name.trim(), 'phone': phone,
        'email': email, 'gstin': gstin, 'address': address,
        'is_active': active ? 1 : 0,
        'created_at_utc_ms': createdAt,
        'updated_at_utc_ms': updatedAt,
      });
    }
    await txn.insert('audit_logs', {
      'id': _id(), 'actor_user_id': null,
      'action': 'terminal_supplier_synced',
      'entity_type': 'supplier', 'entity_id': supplierId,
      'details_json': jsonEncode({
        'source_device_id': event['source_device_id'],
        'updated_at_utc_ms': updatedAt,
      }),
      'created_at_utc_ms': DateTime.now().toUtc().millisecondsSinceEpoch,
    });
  }

  Future<bool> _applyPurchase(
    Transaction txn,
    Map<String, Object?> event,
    Map<String, dynamic> payload,
  ) async {
    final sourceDeviceId = event['source_device_id'] as String;
    final sourceEventKey = event['idempotency_key'] as String;
    final purchaseId = payload['id'];
    final supplierId = payload['supplier_id'];
    final invoice = payload['invoice_number'];
    final total = payload['total_cost_paise'];
    final receivedAt = payload['received_at_utc_ms'];
    final rawItems = payload['items'];
    if (purchaseId is! String || purchaseId.isEmpty ||
        purchaseId != event['entity_id'] ||
        supplierId is! String || supplierId.isEmpty ||
        invoice is! String || invoice.trim().isEmpty || invoice.length > 80 ||
        total is! int || total < 0 ||
        receivedAt is! int || receivedAt <= 0 ||
        rawItems is! List || rawItems.isEmpty || rawItems.length > 100) {
      throw const FormatException('Purchase sync payload is missing valid required fields.');
    }
    // Supplier events may arrive after their purchase when timestamps tie.
    // Keep the receipt pending rather than permanently rejecting valid data.
    final suppliers = await txn.query('suppliers',
      where: 'id = ?', whereArgs: [supplierId], limit: 1);
    if (suppliers.isEmpty) return false;

    final seenSkus = <String>{};
    final seenIds = <String>{};
    var computedTotal = 0;
    final resolvedItems = <Map<String, Object?>>[];
    for (final raw in rawItems) {
      if (raw is! Map<String, dynamic>) {
        throw const FormatException('Purchase line must be an object.');
      }
      final lineId = raw['id'];
      final sku = raw['sku'];
      final itemName = raw['name'];
      final quantity = raw['quantity_milli'];
      final unitCost = raw['unit_cost_paise'];
      final lineTotal = raw['line_total_paise'];
      if (lineId is! String || lineId.isEmpty ||
          sku is! String || sku.isEmpty || sku != sku.trim().toUpperCase() ||
          itemName is! String || itemName.trim().isEmpty || itemName.length > 200 ||
          quantity is! int || quantity <= 0 || quantity > 1000000000 ||
          unitCost is! int || unitCost < 0 || unitCost > 1000000000 ||
          lineTotal is! int || lineTotal < 0 ||
          !seenSkus.add(sku) || !seenIds.add(lineId)) {
        throw const FormatException('Purchase line contains invalid or duplicate values.');
      }
      if (lineTotal != (quantity * unitCost + 500) ~/ 1000) {
        throw const FormatException('Purchase line total does not match quantity and unit cost.');
      }
      computedTotal += lineTotal;
      final matches = await txn.query('menu_items',
        where: 'UPPER(sku) = ?', whereArgs: [sku], limit: 2);
      if (matches.length != 1 || matches.single['inventory_enabled'] != 1) {
        throw StateError(matches.isEmpty
          ? 'No master inventory item has the shared SKU.'
          : 'The shared SKU is ambiguous or inventory is disabled on the master.');
      }
      resolvedItems.add({
        'id': lineId, 'menu_item_id': matches.single['id'],
        'sku': sku, 'name': itemName.trim(),
        'quantity': quantity, 'unit_cost': unitCost,
        'line_total': lineTotal,
      });
    }
    if (computedTotal != total) {
      throw const FormatException('Purchase total does not equal the sum of its lines.');
    }
    final prior = await txn.query('purchases',
      where: 'id = ?', whereArgs: [purchaseId], limit: 1);
    if (prior.isNotEmpty) {
      final existing = prior.single;
      if (existing['supplier_id'] != supplierId ||
          existing['invoice_number'] != invoice.trim() ||
          existing['total_cost_paise'] != total ||
          existing['received_at_utc_ms'] != receivedAt) {
        throw StateError('Incoming purchase conflicts with an existing master purchase.');
      }
      final existingLines = await txn.query('purchase_items',
        where: 'purchase_id = ?', whereArgs: [purchaseId]);
      final sameLines = existingLines.length == resolvedItems.length &&
          resolvedItems.every((line) => existingLines.any((existingLine) =>
            existingLine['sku_snapshot'] == line['sku'] &&
            existingLine['quantity_milli'] == line['quantity'] &&
            existingLine['unit_cost_paise'] == line['unit_cost'] &&
            existingLine['line_total_paise'] == line['line_total']));
      if (!sameLines) {
        throw StateError('Incoming purchase lines conflict with the existing master purchase.');
      }
      return true;
    }
    final duplicateInvoice = await txn.query('purchases', columns: ['id'],
      where: 'supplier_id = ? AND invoice_number = ? COLLATE NOCASE',
      whereArgs: [supplierId, invoice.trim()], limit: 1);
    if (duplicateInvoice.isNotEmpty) {
      throw StateError('This supplier invoice already exists on the master device.');
    }
    await txn.insert('purchases', {
      'id': purchaseId, 'supplier_id': supplierId,
      'invoice_number': invoice.trim(), 'total_cost_paise': total,
      'idempotency_key': 'sync:$sourceDeviceId:$sourceEventKey',
      'received_by_user_id': null, 'received_at_utc_ms': receivedAt,
    });
    for (final line in resolvedItems) {
      await txn.insert('purchase_items', {
        'id': '$sourceDeviceId:${line['id']}',
        'purchase_id': purchaseId,
        'menu_item_id': line['menu_item_id'],
        'sku_snapshot': line['sku'],
        'item_name_snapshot': line['name'],
        'quantity_milli': line['quantity'],
        'unit_cost_paise': line['unit_cost'],
        'line_total_paise': line['line_total'],
      });
    }
    await txn.insert('audit_logs', {
      'id': _id(), 'actor_user_id': null,
      'action': 'terminal_purchase_synced',
      'entity_type': 'purchase', 'entity_id': purchaseId,
      'details_json': jsonEncode({
        'source_device_id': event['source_device_id'],
        'invoice_number': invoice.trim(),
        'supplier_id': supplierId,
        'line_count': resolvedItems.length,
        'total_cost_paise': total,
      }),
      'created_at_utc_ms': DateTime.now().toUtc().millisecondsSinceEpoch,
    });
    return true;
  }

  /// Applies an ingredient ledger delta from one authenticated terminal.
  /// The master computes its own balance; the terminal's stock_after value is
  /// intentionally ignored. Source-device namespacing makes keys globally unique.
  Future<void> _applyIngredientMovement(
    Transaction txn,
    Map<String, Object?> event,
    Map<String, dynamic> payload,
  ) async {
    final sourceDeviceId = event['source_device_id'] as String;
    final movementId = event['entity_id'];
    final ingredientId = payload['ingredient_id'];
    final movementType = payload['movement_type'];
    final delta = payload['quantity_delta_milli'];
    final incomingKey = payload['idempotency_key'];
    final reason = payload['reason'];
    final createdAt = payload['created_at_utc_ms'];
    final referenceId = payload['reference_id'];

    if (movementId is! String || movementId.isEmpty ||
        incomingKey is! String || incomingKey.isEmpty || incomingKey != movementId ||
        ingredientId is! String || ingredientId.isEmpty ||
        movementType is! String ||
        !const {'restock', 'adjustment', 'recipe_sale', 'recipe_sale_void'}.contains(movementType) ||
        delta is! int || delta == 0 ||
        reason is! String || reason.trim().isEmpty || reason.length > 500 ||
        createdAt is! int || createdAt <= 0) {
      throw const FormatException('Ingredient movement payload is missing valid required fields.');
    }
    if (movementType == 'restock' && delta <= 0) {
      throw const FormatException('An ingredient restock must add a positive quantity.');
    }
    if (movementType == 'recipe_sale' && delta >= 0) {
      throw const FormatException('A recipe sale must remove ingredient stock.');
    }
    if (movementType == 'recipe_sale_void' && delta <= 0) {
      throw const FormatException('A recipe sale void must restore ingredient stock.');
    }
    if ((movementType == 'recipe_sale' || movementType == 'recipe_sale_void') &&
        (referenceId is! String || referenceId.isEmpty)) {
      throw const FormatException('Recipe sale movements must reference their source order.');
    }
    if (movementType == 'adjustment' && referenceId != null && referenceId is! String) {
      throw const FormatException('Ingredient adjustment reference is invalid.');
    }

    final masterKey = 'sync:$sourceDeviceId:$incomingKey';
    final prior = await txn.query('ingredient_movements',
      where: 'idempotency_key = ?', whereArgs: [masterKey], limit: 1);
    if (prior.isNotEmpty) {
      final row = prior.single;
      if (row['ingredient_id'] != ingredientId ||
          row['movement_type'] != movementType ||
          row['quantity_delta_milli'] != delta ||
          row['reason'] != reason.trim() ||
          row['reference_id'] != (referenceId is String
              ? '$sourceDeviceId:$referenceId'
              : null)) {
        throw StateError('Incoming ingredient movement conflicts with an existing master movement.');
      }
      return;
    }

    final ingredients = await txn.query('ingredients',
      columns: ['stock_quantity_milli', 'is_active'],
      where: 'id = ?', whereArgs: [ingredientId], limit: 1);
    if (ingredients.isEmpty) {
      throw const SyncDependencyPending('Waiting for the master ingredient catalogue entry.');
    }
    if (ingredients.single['is_active'] != 1) {
      throw StateError('Ingredient is inactive on the master and cannot accept stock movements.');
    }
    if (movementType == 'recipe_sale' || movementType == 'recipe_sale_void') {
      final order = await _orderForSource(txn, referenceId as String, sourceDeviceId, cloudSource: event['source_kind'] == 'cloud');
      if (movementType == 'recipe_sale' &&
          (order['status'] == 'cancelled' || order['status'] == 'completed' ||
           order['payment_status'] == 'refunded')) {
        throw StateError('Ingredient sale cannot be applied to a closed order.');
      }
      if (movementType == 'recipe_sale_void') {
        if (order['status'] != 'cancelled') {
          throw const SyncDependencyPending('Waiting for source order cancellation before restoring ingredient stock.');
        }
        final originalKey = 'sync:$sourceDeviceId:recipe-sale:$referenceId:$ingredientId';
        final original = await txn.query('ingredient_movements',
          where: 'idempotency_key = ?', whereArgs: [originalKey], limit: 1);
        if (original.isEmpty) return;
        if (original.single['movement_type'] != 'recipe_sale' ||
            original.single['quantity_delta_milli'] != -delta ||
            original.single['ingredient_id'] != ingredientId) {
          throw StateError('Ingredient restoration must exactly reverse the synchronized sale.');
        }
      }
    }

    final current = ingredients.single['stock_quantity_milli'] as int;
    final updated = current + delta;
    if (updated < 0) throw StateError('Ingredient movement would make master stock negative.');
    final now = DateTime.now().toUtc().millisecondsSinceEpoch;
    await txn.update('ingredients', {
      'stock_quantity_milli': updated, 'updated_at_utc_ms': now,
    }, where: 'id = ?', whereArgs: [ingredientId]);
    await txn.insert('ingredient_movements', {
      'id': _id(), 'ingredient_id': ingredientId, 'movement_type': movementType,
      'quantity_delta_milli': delta, 'stock_after_milli': updated,
      'reference_id': referenceId is String ? '$sourceDeviceId:$referenceId' : null,
      'idempotency_key': masterKey, 'reason': reason.trim(),
      'actor_user_id': null, 'created_at_utc_ms': now,
    });
    await txn.insert('audit_logs', {
      'id': _id(), 'actor_user_id': null,
      'action': 'terminal_ingredient_movement_synced',
      'entity_type': 'ingredient', 'entity_id': ingredientId,
      'details_json': jsonEncode({
        'source_device_id': sourceDeviceId, 'source_idempotency_key': incomingKey,
        'movement_type': movementType, 'quantity_delta_milli': delta,
        'stock_after_milli': updated, 'reason': reason.trim(),
        'source_created_at_utc_ms': createdAt, 'reference_id': referenceId,
      }),
      'created_at_utc_ms': now,
    });
  }

  Future<void> _applyStockMovement(
    Transaction txn,
    Map<String, Object?> event,
    Map<String, dynamic> payload,
  ) async {
    final sourceDeviceId = event['source_device_id'] as String;
    final eventId = event['entity_id'];
    final sku = payload['sku'];
    final movementType = payload['movement_type'];
    final delta = payload['quantity_delta_milli'];
    final incomingKey = payload['idempotency_key'];
    final reason = payload['reason'];
    final sourceCreatedAt = payload['created_at_utc_ms'];

    if (eventId is! String || eventId.isEmpty ||
        incomingKey is! String || incomingKey.isEmpty ||
        incomingKey != eventId ||
        sku is! String || sku.trim().isEmpty ||
        sku != sku.trim().toUpperCase() ||
        movementType is! String ||
        delta is! int || delta == 0 ||
        reason is! String || reason.trim().isEmpty || reason.length > 500 ||
        sourceCreatedAt is! int || sourceCreatedAt <= 0) {
      throw const FormatException('Stock movement payload is missing valid required fields.');
    }

    // Opening balances are not additive events: several terminals may each
    // have copied the same opening quantity.
    if (!['restock', 'adjustment', 'sale', 'sale_void'].contains(movementType)) {
      throw const FormatException('Unsupported stock movement type.');
    }
    if (movementType == 'restock' && delta <= 0) {
      throw const FormatException('A restock must add a positive quantity.');
    }
    if (movementType == 'sale' && delta >= 0) {
      throw const FormatException('A sale must remove a positive quantity from stock.');
    }
    if (movementType == 'sale_void' && delta <= 0) {
      throw const FormatException('A sale void must restore a positive quantity.');
    }
    final referenceId = payload['reference_id'];
    if ((movementType == 'sale' || movementType == 'sale_void') &&
        (referenceId is! String || referenceId.isEmpty ||
            !incomingKey.startsWith(
              movementType == 'sale' ? 'sale:$referenceId:' : 'sale-void:$referenceId:'))) {
      throw const FormatException('Sale stock movement must reference its source order.');
    }

    final masterKey = 'sync:$sourceDeviceId:$incomingKey';
    final prior = await txn.query('stock_movements',
      where: 'idempotency_key = ?', whereArgs: [masterKey], limit: 1);
    if (prior.isNotEmpty) {
      final row = prior.single;
      final priorAuditRows = await txn.query(
        'audit_logs',
        columns: ['details_json'],
        where: "action = ? AND entity_id = ?",
        whereArgs: ['terminal_stock_movement_synced', row['menu_item_id']],
      );
      Map<String, dynamic>? priorDetails;
      for (final audit in priorAuditRows) {
        final decoded = jsonDecode(audit['details_json'] as String);
        if (decoded is Map<String, dynamic> &&
            decoded['source_device_id'] == sourceDeviceId &&
            decoded['source_idempotency_key'] == incomingKey) {
          priorDetails = decoded;
          break;
        }
      }
      if (row['movement_type'] != movementType ||
          row['quantity_delta_milli'] != delta ||
          row['reason'] != reason.trim() ||
          priorDetails == null ||
          priorDetails['sku'] != sku) {
        throw StateError('Incoming stock movement conflicts with an existing master movement.');
      }
      return;
    }

    final matches = await txn.query('menu_items',
      where: 'UPPER(sku) = ?', whereArgs: [sku], limit: 2);
    if (matches.length != 1) {
      throw StateError(matches.isEmpty
          ? 'No master menu item has the shared SKU $sku.'
          : 'The shared SKU $sku is ambiguous on the master device.');
    }
    final item = matches.single;
    if (item['inventory_enabled'] != 1) {
      throw StateError('Inventory tracking is not enabled for master item $sku.');
    }

    if (movementType == 'sale' || movementType == 'sale_void') {
      final order = await _orderForSource(txn, referenceId as String, sourceDeviceId, cloudSource: event['source_kind'] == 'cloud');
      if (movementType == 'sale') {
        if (order['status'] == 'cancelled' || order['status'] == 'completed' ||
            order['payment_status'] == 'refunded') {
          throw StateError('Sale stock movement cannot be applied to a closed order.');
        }
        final itemRows = await txn.query('order_items',
          columns: ['quantity_milli'],
          where: 'order_id = ? AND sku_snapshot = ?',
          whereArgs: [referenceId, sku]);
        if (itemRows.isEmpty) {
          throw StateError('Sale SKU $sku is not present in the synchronized order snapshot.');
        }
        final orderedQuantity = itemRows.fold<int>(
          0, (sum, row) => sum + (row['quantity_milli'] as int));
        final priorSales = await txn.query('audit_logs',
          columns: ['details_json'],
          where: "action = ? AND entity_id = ?",
          whereArgs: ['terminal_stock_movement_synced', item['id']]);
        var alreadyDeducted = 0;
        for (final audit in priorSales) {
          final details = jsonDecode(audit['details_json'] as String);
          if (details is Map<String, dynamic> &&
              details['source_device_id'] == sourceDeviceId &&
              details['order_id'] == referenceId &&
              details['sku'] == sku &&
              details['movement_type'] == 'sale') {
            alreadyDeducted += -(details['quantity_delta_milli'] as int);
          }
        }
        if (-delta > orderedQuantity - alreadyDeducted) {
          throw StateError('Sale stock quantity exceeds the remaining quantity in the order snapshot.');
        }
      } else {
        if (order['status'] != 'cancelled') {
          throw const SyncDependencyPending('Waiting for the source order cancellation before restoring sale stock.');
        }
        final localItemId = incomingKey.substring('sale-void:$referenceId:'.length);
        if (localItemId.isEmpty) {
          throw const FormatException('Sale void idempotency key is invalid.');
        }
        final originalSale = await txn.query('stock_movements',
          where: 'idempotency_key = ?',
          whereArgs: ['sync:$sourceDeviceId:sale:$referenceId:$localItemId'],
          limit: 1);
        // If the original sale never reached the master, the cancelled
        // order must not add stock here. A late sale event will be rejected
        // against the cancelled order, leaving the master's quantity correct.
        if (originalSale.isEmpty) return;
        if (originalSale.single['movement_type'] != 'sale' ||
            originalSale.single['menu_item_id'] != item['id'] ||
            originalSale.single['quantity_delta_milli'] != -delta) {
          throw StateError('Sale void must exactly reverse a previously synchronized sale movement.');
        }
      }
    }

    final current = item['stock_quantity_milli'] as int;
    final updated = current + delta;
    if (updated < 0) {
      throw StateError('Stock movement would make master inventory negative.');
    }
    final now = DateTime.now().toUtc().millisecondsSinceEpoch;
    await txn.update('menu_items', {
      'stock_quantity_milli': updated,
      'updated_at_utc_ms': now,
    }, where: 'id = ?', whereArgs: [item['id']]);
    await txn.insert('stock_movements', {
      'id': _id(),
      'menu_item_id': item['id'],
      'movement_type': movementType,
      'quantity_delta_milli': delta,
      'stock_after_milli': updated,
      'reference_id': '$sourceDeviceId:$incomingKey',
      'idempotency_key': masterKey,
      'reason': reason.trim(),
      'actor_user_id': null,
      'created_at_utc_ms': now,
    });
    await txn.insert('audit_logs', {
      'id': _id(),
      'actor_user_id': null,
      'action': 'terminal_stock_movement_synced',
      'entity_type': 'menu_item',
      'entity_id': item['id'],
      'details_json': jsonEncode({
        'source_device_id': sourceDeviceId,
        'sku': sku,
        'movement_type': movementType,
        'quantity_delta_milli': delta,
        'stock_after_milli': updated,
        'reason': reason.trim(),
        'source_idempotency_key': incomingKey,
        'order_id': (movementType == 'sale' || movementType == 'sale_void') ? referenceId : null,
        'source_created_at_utc_ms': sourceCreatedAt,
      }),
      'created_at_utc_ms': now,
    });
  }

  Future<void> _applyReceiptPrint(
    Transaction txn,
    Map<String, Object?> event,
    Map<String, dynamic> payload,
  ) async {
    final sourceDeviceId = event['source_device_id'] as String;
    final id = payload['id'];
    final orderId = payload['order_id'];
    final billId = payload['bill_id'];
    final format = payload['format'];
    final sourceKey = payload['idempotency_key'];
    final createdAt = payload['created_at_utc_ms'];
    final printedBy = payload['printed_by_user_id'];
    if (id is! String || id.isEmpty || id != event['entity_id'] ||
        orderId is! String || orderId.isEmpty ||
        (billId != null && (billId is! String || billId.isEmpty)) ||
        !['pdf', 'thermal'].contains(format) ||
        sourceKey is! String || sourceKey.isEmpty ||
        createdAt is! int || createdAt <= 0 ||
        (printedBy != null && (printedBy is! String || printedBy.isEmpty))) {
      throw const FormatException('Receipt print payload is missing valid required fields.');
    }
    await _orderForSource(txn, orderId, sourceDeviceId, cloudSource: event['source_kind'] == 'cloud');
    if (billId != null) {
      final bills = await txn.query('split_bills', columns: ['id'],
        where: 'id = ? AND order_id = ?', whereArgs: [billId, orderId], limit: 1);
      if (bills.isEmpty) {
        throw const SyncDependencyPending('Waiting for the split bill before applying receipt print history.');
      }
    }
    final masterKey = 'sync:$sourceDeviceId:$sourceKey';
    final existing = await txn.query('receipt_prints',
      where: 'idempotency_key = ?', whereArgs: [masterKey], limit: 1);
    if (existing.isNotEmpty) {
      final row = existing.single;
      if (row['order_id'] != orderId || row['bill_id'] != billId ||
          row['format'] != format || row['created_at_utc_ms'] != createdAt) {
        throw StateError('Incoming receipt print conflicts with an existing receipt history entry.');
      }
      return;
    }
    final now = DateTime.now().toUtc().millisecondsSinceEpoch;
    await txn.insert('receipt_prints', {
      'id': _id(),
      'order_id': orderId,
      'bill_id': billId,
      'format': format,
      'idempotency_key': masterKey,
      'printed_by_user_id': null,
      'created_at_utc_ms': createdAt,
    });
    await txn.insert('audit_logs', {
      'id': _id(),
      'actor_user_id': null,
      'action': 'terminal_receipt_print_synced',
      'entity_type': 'receipt_print',
      'entity_id': id,
      'details_json': jsonEncode({
        'source_device_id': sourceDeviceId,
        'source_receipt_id': id,
        'source_idempotency_key': sourceKey,
        'order_id': orderId,
        'bill_id': billId,
        'format': format,
        'printed_by_user_id': printedBy,
        'source_created_at_utc_ms': createdAt,
      }),
      'created_at_utc_ms': now,
    });
  }

  Future<void> _applyOrderLifecycle(
    Transaction txn,
    Map<String, Object?> event,
    Map<String, dynamic> payload,
  ) async {
    final sourceDeviceId = event['source_device_id'] as String;
    final orderId = payload['id'];
    final status = payload['status'];
    final updatedAt = payload['updated_at_utc_ms'];

    if (orderId is! String || orderId.isEmpty ||
        orderId != event['entity_id'] ||
        !['placed', 'preparing', 'ready', 'served', 'completed', 'cancelled'].contains(status) ||
        updatedAt is! int || updatedAt <= 0 ||
        payload.keys.any((key) =>
            !['id', 'status', 'updated_at_utc_ms'].contains(key))) {
      throw const FormatException('Order lifecycle payload is missing valid required fields.');
    }

    final order = await _orderForSource(txn, orderId, sourceDeviceId, cloudSource: event['source_kind'] == 'cloud');
    final current = order['status'] as String;
    if (current == status) return;

    if (status == 'completed') {
      if (current != 'served' || order['payment_status'] != 'paid') {
        throw StateError('An order can be completed only after it is served and fully paid.');
      }
    } else if (status == 'cancelled') {
      if (current == 'served' || current == 'completed' ||
          current == 'cancelled' || order['payment_status'] != 'unpaid') {
        throw StateError('An order cannot be cancelled in its current state.');
      }
    } else {
      const progression = {
        'placed': 0, 'preparing': 1, 'ready': 2, 'served': 3,
      };
      final currentRank = progression[current];
      final nextRank = progression[status as String];
      if (currentRank == null || nextRank == null || nextRank < currentRank ||
          (nextRank > currentRank + 1 && current != 'placed')) {
        throw StateError('Order cannot move from $current to $status.');
      }
    }

    final now = DateTime.now().toUtc().millisecondsSinceEpoch;
    await txn.update('orders', {
      'status': status,
      'updated_at_utc_ms': now,
      'synced_at_utc_ms': now,
    }, where: 'id = ?', whereArgs: [orderId]);
    await txn.insert('audit_logs', {
      'id': _id(),
      'actor_user_id': null,
      'action': 'terminal_order_status_synced',
      'entity_type': 'order',
      'entity_id': orderId,
      'details_json': jsonEncode({
        'source_device_id': sourceDeviceId,
        'from': current,
        'to': status,
        'source_updated_at_utc_ms': updatedAt,
      }),
      'created_at_utc_ms': now,
    });
  }

  Future<void> _applyOrder(
    Transaction txn,
    Map<String, Object?> event,
    Map<String, dynamic> payload,
  ) async {
    if (!payload.containsKey('items')) {
      if (payload.containsKey('payment_status')) {
        await _applyOrderPaymentStatus(txn, event, payload);
      } else {
        await _applyOrderLifecycle(txn, event, payload);
      }
      return;
    }

    final sourceDeviceId = event['source_device_id'] as String;
    final orderId = payload['id'];
    final orderNumber = payload['order_number'];
    final orderType = payload['order_type'];
    final sourceTableId = payload['table_id'];
    final customerName = payload['customer_name'];
    final customerPhone = payload['customer_phone'];
    final orderNotes = payload['notes'];
    final subtotal = payload['subtotal_paise'];
    final discount = payload['discount_paise'] ?? 0;
    final serviceCharge = payload['service_charge_paise'] ?? 0;
    final tax = payload['tax_paise'];
    final total = payload['total_paise'];
    final createdAt = payload['created_at_utc_ms'];
    final rawItems = payload['items'];

    if (orderId is! String || orderId.isEmpty ||
        orderId != event['entity_id'] ||
        orderNumber is! String || orderNumber.isEmpty ||
        !['dine_in', 'takeaway', 'delivery'].contains(orderType) ||
        (sourceTableId != null && (sourceTableId is! String || sourceTableId.isEmpty)) ||
        (customerName != null && customerName is! String) ||
        (customerPhone != null && customerPhone is! String) ||
        (orderNotes != null && orderNotes is! String) ||
        subtotal is! int || subtotal < 0 ||
        discount is! int || discount < 0 || discount > subtotal ||
        serviceCharge is! int || serviceCharge < 0 ||
        tax is! int || tax < 0 ||
        total is! int || total != subtotal - discount + tax + serviceCharge ||
        createdAt is! int || createdAt <= 0 ||
        rawItems is! List || rawItems.isEmpty || rawItems.length > 200) {
      throw const FormatException('Order payload is missing valid required fields.');
    }

    final itemRows = <Map<String, Object?>>[];
    for (final raw in rawItems) {
      if (raw is! Map<String, dynamic>) {
        throw const FormatException('Order item must be an object.');
      }
      final id = raw['id'];
      final name = raw['item_name_snapshot'];
      final quantity = raw['quantity_milli'];
      final unitPrice = raw['unit_price_paise'];
      final taxRate = raw['tax_rate_basis_points'];
      final discount = raw['discount_paise'];
      final lineTotal = raw['line_total_paise'];
      final itemCreatedAt = raw['created_at_utc_ms'];
      final skuSnapshot = raw['sku_snapshot'];
      if (skuSnapshot != null &&
          (skuSnapshot is! String || skuSnapshot.isEmpty ||
              skuSnapshot != skuSnapshot.trim().toUpperCase())) {
        throw const FormatException('Order contains an invalid SKU snapshot.');
      }
      if (id is! String || id.isEmpty || name is! String || name.isEmpty ||
          quantity is! int || quantity <= 0 ||
          unitPrice is! int || unitPrice < 0 ||
          taxRate is! int || taxRate < 0 || taxRate > 10000 ||
          discount is! int || discount < 0 ||
          lineTotal is! int || lineTotal < 0 ||
          itemCreatedAt is! int || itemCreatedAt <= 0) {
        throw const FormatException('Order contains an invalid item snapshot.');
      }
      final rawModifiers = raw['modifiers'] ?? const [];
      if (rawModifiers is! List || rawModifiers.length > 50) {
        throw const FormatException('Order modifier snapshot must be a list of at most 50 entries.');
      }
      final modifierRows = <Map<String, Object?>>[];
      for (final modifier in rawModifiers) {
        if (modifier is! Map<String, dynamic> ||
            modifier['group_name_snapshot'] is! String ||
            (modifier['group_name_snapshot'] as String).trim().isEmpty ||
            modifier['option_name_snapshot'] is! String ||
            (modifier['option_name_snapshot'] as String).trim().isEmpty ||
            !['variant', 'addon'].contains(modifier['modifier_type']) ||
            modifier['unit_price_delta_paise'] is! int ||
            (modifier['unit_price_delta_paise'] as int) < 0 ||
            modifier['quantity_milli'] is! int ||
            (modifier['quantity_milli'] as int) <= 0 ||
            modifier['created_at_utc_ms'] is! int) {
          throw const FormatException('Order contains an invalid modifier snapshot.');
        }
        modifierRows.add({
          'source_option_id': modifier['source_option_id'] is String ? modifier['source_option_id'] : null,
          'group_name_snapshot': modifier['group_name_snapshot'],
          'option_name_snapshot': modifier['option_name_snapshot'],
          'modifier_type': modifier['modifier_type'],
          'unit_price_delta_paise': modifier['unit_price_delta_paise'],
          'quantity_milli': modifier['quantity_milli'],
          'created_at_utc_ms': modifier['created_at_utc_ms'],
        });
      }
      itemRows.add({
        '_modifiers': modifierRows,
        'id': id,
        'order_id': orderId,
        // Menu catalogue IDs are device-local. Preserve the immutable name,
        // quantity and price snapshot; link to a master menu row only if it exists.
        'menu_item_id': null,
        'sku_snapshot': skuSnapshot,
        'item_name_snapshot': name,
        'quantity_milli': quantity,
        'unit_price_paise': unitPrice,
        'tax_rate_basis_points': taxRate,
        'discount_paise': discount,
        'line_total_paise': lineTotal,
        'notes': raw['notes'] is String ? raw['notes'] as String : null,
        'created_at_utc_ms': itemCreatedAt,
      });
    }

    final existing = await txn.query('orders',
      where: 'id = ? OR idempotency_key = ?',
      whereArgs: [orderId, 'sync:$sourceDeviceId:$orderId'], limit: 1);
    if (existing.isNotEmpty) {
      final row = existing.single;
      final sameOrder = row['id'] == orderId &&
          row['order_number'] == orderNumber &&
          row['order_type'] == orderType &&
          row['customer_name'] == customerName &&
          row['customer_phone'] == customerPhone &&
          row['notes'] == orderNotes &&
          row['subtotal_paise'] == subtotal &&
          row['discount_paise'] == discount &&
          row['service_charge_paise'] == serviceCharge &&
          row['tax_paise'] == tax &&
          row['total_paise'] == total &&
          row['created_at_utc_ms'] == createdAt &&
          row['device_id'] == sourceDeviceId &&
          row['idempotency_key'] == 'sync:$sourceDeviceId:$orderId';
      final priorItems = await txn.query(
        'order_items',
        where: 'order_id = ?',
        whereArgs: [orderId],
      );
      const snapshotFields = [
        'id', 'sku_snapshot', 'item_name_snapshot', 'quantity_milli',
        'unit_price_paise', 'tax_rate_basis_points', 'discount_paise',
        'line_total_paise', 'notes', 'created_at_utc_ms',
      ];
      final priorById = {
        for (final item in priorItems) item['id'] as String: item,
      };
      var sameItems = priorItems.length == itemRows.length;
      for (final incoming in itemRows) {
        final priorItem = priorById[incoming['id']];
        if (priorItem == null || snapshotFields.any((field) => priorItem[field] != incoming[field])) {
          sameItems = false;
          break;
        }
        final priorModifiers = await txn.query('order_item_modifiers',
          where: 'order_item_id = ?', whereArgs: [incoming['id']],
          orderBy: 'group_name_snapshot, option_name_snapshot');
        final incomingModifiers = List<Map<String, Object?>>.from(incoming['_modifiers'] as List)
          ..sort((a, b) => ('${a['group_name_snapshot']}:${a['option_name_snapshot']}').compareTo(
            '${b['group_name_snapshot']}:${b['option_name_snapshot']}'));
        final normalizedPrior = priorModifiers.map((m) => {
          'source_option_id': m['source_option_id'],
          'group_name_snapshot': m['group_name_snapshot'],
          'option_name_snapshot': m['option_name_snapshot'],
          'modifier_type': m['modifier_type'],
          'unit_price_delta_paise': m['unit_price_delta_paise'],
          'quantity_milli': m['quantity_milli'],
          'created_at_utc_ms': m['created_at_utc_ms'],
        }).toList();
        if (jsonEncode(normalizedPrior) != jsonEncode(incomingModifiers)) {
          sameItems = false;
          break;
        }
      }
      if (!sameOrder || !sameItems) {
        throw StateError(
          'Incoming order conflicts with an existing master order or source terminal.',
        );
      }
      return;
    }

    final now = DateTime.now().toUtc().millisecondsSinceEpoch;
    final localTable = sourceTableId is String
        ? await txn.query('dining_tables', columns: ['id'],
            where: 'id = ?', whereArgs: [sourceTableId], limit: 1)
        : <Map<String, Object?>>[];
    await txn.insert('orders', {
      'id': orderId,
      'order_number': orderNumber,
      'order_type': orderType,
      // Preserve a table assignment only when the same stable table identity
      // exists locally; never attach an unrelated table by name or position.
      'table_id': localTable.isEmpty ? null : sourceTableId,
      'customer_name': customerName,
      'customer_phone': customerPhone,
      'status': 'placed',
      'payment_status': 'unpaid',
      'subtotal_paise': subtotal,
      'discount_paise': discount,
      'service_charge_paise': serviceCharge,
      'tax_paise': tax,
      'total_paise': total,
      'notes': orderNotes,
      'idempotency_key': 'sync:$sourceDeviceId:$orderId',
      'device_id': sourceDeviceId,
      'created_by_user_id': null,
      'created_at_utc_ms': createdAt,
      'updated_at_utc_ms': now,
      'synced_at_utc_ms': now,
    });
    for (final item in itemRows) {
      final modifierRows = List<Map<String, Object?>>.from(item.remove('_modifiers') as List);
      await txn.insert('order_items', item);
      for (final modifier in modifierRows) {
        await txn.insert('order_item_modifiers', {
          'id': _id(), 'order_item_id': item['id'], ...modifier,
        });
      }
    }

    // Rebuild the same station-specific KOT split on the master using the
    // immutable SKU snapshot. Catalogue IDs are terminal-local, but SKU is shared.
    final defaultRows = await txn.query('kitchen_stations',
      columns: ['id', 'name'], where: 'name = ? COLLATE NOCASE AND is_active = 1',
      whereArgs: ['Main Kitchen'], limit: 1);
    if (defaultRows.isEmpty) {
      throw const SyncDependencyPending('The master Main Kitchen station is not configured.');
    }
    final grouped = <String, List<Map<String, Object?>>>{};
    final stationNames = <String, String>{};
    for (final item in itemRows) {
      final sku = item['sku_snapshot'] as String?;
      final stationRows = sku == null ? <Map<String, Object?>>[] : await txn.rawQuery('''
        SELECT s.id, s.name FROM menu_items m
        JOIN menu_item_kitchen_stations ms ON ms.menu_item_id = m.id
        JOIN kitchen_stations s ON s.id = ms.station_id
        WHERE m.sku = ? AND s.is_active = 1 LIMIT 1
      ''', [sku]);
      if (sku != null && stationRows.isEmpty) {
        final pendingRoutes = await txn.query('sync_inbox',
          columns: ['payload_json'],
          where: "entity_type = 'menu_item_kitchen_station' AND status = 'received'");
        final routePending = pendingRoutes.any((row) {
          final route = jsonDecode(row['payload_json'] as String);
          return route is Map<String, dynamic> && route['sku'] == sku;
        });
        if (routePending) {
          throw const SyncDependencyPending('Waiting for the menu item kitchen route before creating its KOT.');
        }
      }
      final station = stationRows.isEmpty ? defaultRows.single : stationRows.single;
      final stationId = station['id'] as String;
      grouped.putIfAbsent(stationId, () => []).add(item);
      stationNames[stationId] = station['name'] as String;
    }
    for (final entry in grouped.entries) {
      final stationId = entry.key;
      final stationName = stationNames[stationId]!;
      final normalizedStationCode = stationName.toUpperCase().replaceAll(RegExp(r'[^A-Z0-9]+'), '');
      final stationCode = normalizedStationCode.length > 8
          ? normalizedStationCode.substring(0, 8) : normalizedStationCode;
      final ticketId = _id();
      final ticketNumber = 'KOT-$orderNumber-${stationCode.isEmpty ? stationId.substring(0, 6).toUpperCase() : stationCode}-${stationId.substring(0, 4).toUpperCase()}';
      await txn.insert('kot_tickets', {
        'id': ticketId, 'order_id': orderId, 'ticket_number': ticketNumber,
        'station_id': stationId, 'status': 'queued',
        'fired_at_utc_ms': now, 'prep_target_minutes': 15,
        'created_at_utc_ms': createdAt, 'updated_at_utc_ms': now,
      });
      for (final item in entry.value) {
        final kotItemId = _id();
        await txn.insert('kot_items', {
          'id': kotItemId, 'kot_ticket_id': ticketId,
          'order_item_id': item['id'],
          'quantity_milli': item['quantity_milli'], 'status': 'queued',
        });
      }
      await txn.insert('kot_ticket_events', {
        'id': _id(), 'kot_ticket_id': ticketId, 'event_type': 'fired',
        'payload_json': jsonEncode({'source_device_id': sourceDeviceId,
          'station_id': stationId, 'station_name': stationName}),
        'idempotency_key': 'sync:$sourceDeviceId:kot-fired:$orderId:$stationId',
        'actor_user_id': null, 'created_at_utc_ms': now,
      });
    }
    await txn.insert('audit_logs', {
      'id': _id(),
      'actor_user_id': null,
      'action': 'terminal_order_synced',
      'entity_type': 'order',
      'entity_id': orderId,
      'details_json': jsonEncode({
        'source_device_id': sourceDeviceId,
        'order_number': orderNumber,
        'total_paise': total,
      }),
      'created_at_utc_ms': now,
    });
  }

  /// Applies only reversible catalogue tombstones. Financial and historical
  /// records are immutable: order/payment/refund deletion must use their
  /// dedicated cancellation, void or refund lifecycle instead.
  Future<void> _applyDelete(
    Transaction txn,
    Map<String, Object?> event,
    Map<String, dynamic> payload,
  ) async {
    final entityId = event['entity_id'];
    final payloadId = payload['id'];
    if (entityId is! String || entityId.isEmpty ||
        (payloadId != null && payloadId != entityId)) {
      throw const FormatException('Sync delete identity does not match its event.');
    }
    final now = DateTime.now().toUtc().millisecondsSinceEpoch;
    switch (event['entity_type']) {
      case 'menu_category':
        await txn.update('categories', {'is_active': 0, 'updated_at_utc_ms': now},
          where: 'id = ?', whereArgs: [entityId]);
        break;
      case 'menu_item':
        await txn.update('menu_items', {'is_available': 0, 'updated_at_utc_ms': now},
          where: 'id = ?', whereArgs: [entityId]);
        break;
      case 'menu_option_group':
        final menuItemId = payload['menu_item_id'];
        if (menuItemId is String && menuItemId.isNotEmpty) {
          await txn.delete('menu_item_modifier_groups',
            where: 'menu_item_id = ? AND group_id = ?',
            whereArgs: [menuItemId, entityId]);
          final remaining = await txn.query('menu_item_modifier_groups',
            columns: ['menu_item_id'], where: 'group_id = ?',
            whereArgs: [entityId], limit: 1);
          if (remaining.isEmpty) {
            await txn.update('menu_modifier_groups', {
              'is_active': 0, 'updated_at_utc_ms': now,
            }, where: 'id = ?', whereArgs: [entityId]);
          }
        } else {
          await txn.update('menu_modifier_groups', {
            'is_active': 0, 'updated_at_utc_ms': now,
          }, where: 'id = ?', whereArgs: [entityId]);
        }
        break;
      case 'menu_item_option':
        await txn.update('menu_modifier_options', {
          'is_available': 0, 'updated_at_utc_ms': now,
        }, where: 'id = ?', whereArgs: [entityId]);
        break;
      case 'dining_table_section':
        await txn.update('dining_table_sections', {
          'is_active': 0, 'updated_at_utc_ms': now,
        }, where: 'id = ?', whereArgs: [entityId]);
        break;
      case 'dining_table':
        await txn.update('dining_tables', {
          'is_active': 0,
        }, where: 'id = ?', whereArgs: [entityId]);
        break;
      case 'kitchen_station':
        await txn.update('kitchen_stations', {
          'is_active': 0, 'updated_at_utc_ms': now,
        }, where: 'id = ?', whereArgs: [entityId]);
        break;
      case 'supplier':
        await txn.update('suppliers', {
          'is_active': 0, 'updated_at_utc_ms': now,
        }, where: 'id = ?', whereArgs: [entityId]);
        break;
      case 'menu_item_kitchen_station':
        await txn.delete('menu_item_kitchen_stations',
          where: 'menu_item_id = ?', whereArgs: [entityId]);
        break;
      default:
        throw FormatException(
          'Delete is not supported for ${event['entity_type']}. Use its business lifecycle action instead.',
        );
    }
  }

  Future<void> _reject(Database db, String id, String reason) async {
    final clean = reason.length > 1000 ? reason.substring(0, 1000) : reason;
    await db.update('sync_inbox', {
      'status': 'rejected',
      'processed_at_utc_ms': DateTime.now().toUtc().millisecondsSinceEpoch,
      'last_error': clean,
    }, where: "id = ? AND status = 'received'", whereArgs: [id]);
  }
}

class InboxProcessResult {
  const InboxProcessResult({required this.processed, required this.rejected});
  final int processed;
  final int rejected;
}
