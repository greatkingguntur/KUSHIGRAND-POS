import 'dart:convert';
import 'dart:math';

import 'package:sqflite/sqflite.dart';

import 'app_database.dart';

/// Applies durable inbox events to the master's business tables.
///
/// Order, payment, kitchen-ticket, and supported stock updates are applied
/// transactionally. Unsupported or unsafe event types are rejected explicitly.
class SyncInboxProcessor {
  SyncInboxProcessor(this._database);

  final AppDatabase _database;

  static String _id() {
    final random = Random.secure();
    return List.generate(32, (_) => random.nextInt(16).toRadixString(16)).join();
  }

  Future<InboxProcessResult> processReceived({int limit = 50}) async {
    if (limit < 1 || limit > 500) {
      throw ArgumentError.value(limit, 'limit', 'Must be between 1 and 500.');
    }
    final db = await _database.database;
    final rows = await db.query(
      'sync_inbox',
      where: "status = 'received'",
      orderBy: 'received_at_utc_ms ASC, id ASC',
      limit: limit,
    );
    var processed = 0;
    var rejected = 0;
    for (final row in rows) {
      try {
        final applied = await db.transaction((txn) async {
          final current = await txn.query('sync_inbox',
            where: "id = ? AND status = 'received'",
            whereArgs: [row['id']], limit: 1);
          if (current.isEmpty) return false;
          final event = current.single;
          if (event['operation'] != 'upsert') {
            throw const FormatException('Unsupported sync operation. Only upserts are supported.');
          }
          final decoded = jsonDecode(event['payload_json'] as String);
          if (decoded is! Map<String, dynamic>) {
            throw const FormatException('Sync payload must be a JSON object.');
          }
          switch (event['entity_type']) {
            case 'order':
              await _applyOrder(txn, event, decoded);
              break;
            case 'payment':
              await _applyPayment(txn, event, decoded);
              break;
            case 'refund':
              await _applyRefund(txn, event, decoded);
              break;
            case 'kot_ticket':
              await _applyKotStatus(txn, event, decoded);
              break;
            case 'stock_movement':
              await _applyStockMovement(txn, event, decoded);
              break;
            case 'supplier':
              await _applySupplier(txn, event, decoded);
              break;
            case 'purchase':
              if (!await _applyPurchase(txn, event, decoded)) return false;
              break;
            default:
              throw const FormatException('Unsupported sync event type.');
          }
          await txn.update('sync_inbox', {
            'status': 'processed',
            'processed_at_utc_ms': DateTime.now().toUtc().millisecondsSinceEpoch,
            'last_error': null,
          }, where: 'id = ?', whereArgs: [event['id']]);
          return true;
        });
        if (applied) processed++;
      } on FormatException catch (error) {
        await _reject(db, row['id'] as String, error.message);
        rejected++;
      } on ArgumentError catch (error) {
        await _reject(db, row['id'] as String, error.message);
        rejected++;
      } on StateError catch (error) {
        await _reject(db, row['id'] as String, error.message);
        rejected++;
      }
    }
    return InboxProcessResult(processed: processed, rejected: rejected);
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

    final orders = await txn.query('orders',
      where: 'id = ? AND device_id = ?', whereArgs: [orderId, sourceDeviceId], limit: 1);
    if (orders.isEmpty) {
      throw StateError('Kitchen status references an order that has not been synchronized.');
    }
    final order = orders.single;
    final tickets = await txn.query('kot_tickets',
      where: 'order_id = ?', whereArgs: [orderId], limit: 2);
    if (tickets.length != 1) {
      throw StateError('Master kitchen ticket is missing or ambiguous for this order.');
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
    }, where: 'id = ?', whereArgs: [ticket['id']]);
    await txn.update('kot_items', {'status': status},
      where: 'kot_ticket_id = ?', whereArgs: [ticket['id']]);
    final orderStatus = status == 'cancelled' ? 'cancelled'
        : status == 'preparing' ? 'preparing'
        : status == 'ready' ? 'ready' : 'served';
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

  Future<void> _applyPayment(
    Transaction txn,
    Map<String, Object?> event,
    Map<String, dynamic> payload,
  ) async {
    final sourceDeviceId = event['source_device_id'] as String;
    final paymentId = payload['id'];
    final orderId = payload['order_id'];
    final method = payload['method'];
    final amount = payload['amount_paise'];
    final createdAt = payload['created_at_utc_ms'];
    final reference = payload['reference_number'];

    if (paymentId is! String || paymentId.isEmpty ||
        paymentId != event['entity_id'] ||
        orderId is! String || orderId.isEmpty ||
        !['cash', 'upi', 'card', 'other'].contains(method) ||
        amount is! int || amount <= 0 ||
        createdAt is! int || createdAt <= 0 ||
        (reference != null && reference is! String)) {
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
          row['payment_method'] != method || row['amount_paise'] != amount ||
          row['device_id'] != sourceDeviceId ||
          normalizedReference(row['reference_number']) !=
              normalizedReference(reference)) {
        throw StateError('Incoming payment conflicts with an existing master payment.');
      }
      return;
    }

    final orders = await txn.query('orders',
      where: 'id = ? AND device_id = ?', whereArgs: [orderId, sourceDeviceId], limit: 1);
    if (orders.isEmpty) {
      throw StateError('Payment references an order that has not been synchronized.');
    }
    final order = orders.single;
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

    final now = DateTime.now().toUtc().millisecondsSinceEpoch;
    await txn.insert('payments', {
      'id': paymentId,
      'order_id': orderId,
      'payment_method': method,
      'amount_paise': amount,
      'reference_number': reference,
      'status': 'captured',
      'idempotency_key': 'sync:$sourceDeviceId:$paymentId',
      'device_id': sourceDeviceId,
      'created_at_utc_ms': createdAt,
    });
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

    final payments = await txn.query(
      'payments',
      where: 'id = ? AND order_id = ? AND device_id = ?',
      whereArgs: [paymentId, orderId, sourceDeviceId],
      limit: 1,
    );
    if (payments.isEmpty) {
      throw StateError('Refund references a payment that has not been synchronized by this terminal.');
    }
    final payment = payments.single;
    if (payment['status'] != 'captured' || payment['amount_paise'] != amount) {
      throw StateError('Refund must match one captured payment in full.');
    }

    final orders = await txn.query(
      'orders',
      where: 'id = ? AND device_id = ?',
      whereArgs: [orderId, sourceDeviceId],
      limit: 1,
    );
    if (orders.isEmpty) {
      throw StateError('Refund references an order that has not been synchronized by this terminal.');
    }
    if (orders.single['payment_status'] != 'paid') {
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
      if (totals.single['paid'] == orders.single['total_paise'] &&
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

    final orders = await txn.query('orders',
      where: 'id = ? AND device_id = ?',
      whereArgs: [orderId, sourceDeviceId], limit: 1);
    if (orders.isEmpty) {
      throw StateError('Refund status references an order not synchronized by this terminal.');
    }
    if (orders.single['payment_status'] == 'refunded') return;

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
        paidTotal == orders.single['total_paise'];
    if (!allRefunded) {
      throw StateError('Order cannot be marked refunded until every captured payment is fully refunded.');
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
          !RegExp(r'^[^\\s@]+@[^\\s@]+\\.[^\\s@]+    Transaction txn,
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
      final orders = await txn.query('orders',
        where: 'id = ? AND device_id = ?',
        whereArgs: [referenceId, sourceDeviceId], limit: 1);
      if (orders.isEmpty) {
        throw StateError('Sale stock movement references an order not synchronized by this terminal.');
      }
      final order = orders.single;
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
          throw StateError('Sale stock can be restored only after its order is cancelled.');
        }
        final localItemId = incomingKey.substring('sale-void:$referenceId:'.length);
        if (localItemId.isEmpty) {
          throw const FormatException('Sale void idempotency key is invalid.');
        }
        final originalSale = await txn.query('stock_movements',
          where: 'idempotency_key = ?',
          whereArgs: ['sync:$sourceDeviceId:sale:$referenceId:$localItemId'],
          limit: 1);
        if (originalSale.isEmpty ||
            originalSale.single['movement_type'] != 'sale' ||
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
        !['completed', 'cancelled'].contains(status) ||
        updatedAt is! int || updatedAt <= 0 ||
        payload.keys.any((key) =>
            !['id', 'status', 'updated_at_utc_ms'].contains(key))) {
      throw const FormatException('Order lifecycle payload is missing valid required fields.');
    }

    final rows = await txn.query(
      'orders',
      where: 'id = ? AND device_id = ?',
      whereArgs: [orderId, sourceDeviceId],
      limit: 1,
    );
    if (rows.isEmpty) {
      throw StateError('Order lifecycle update references an order that has not been synchronized by this terminal.');
    }
    final order = rows.single;
    final current = order['status'] as String;
    if (current == status) return;

    if (status == 'completed') {
      if (current != 'served' || order['payment_status'] != 'paid') {
        throw StateError('An order can be completed only after it is served and fully paid.');
      }
    } else if (current == 'served' || current == 'completed' ||
        current == 'cancelled' || order['payment_status'] != 'unpaid') {
      throw StateError('An order cannot be cancelled in its current state.');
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
    final subtotal = payload['subtotal_paise'];
    final tax = payload['tax_paise'];
    final total = payload['total_paise'];
    final createdAt = payload['created_at_utc_ms'];
    final rawItems = payload['items'];

    if (orderId is! String || orderId.isEmpty ||
        orderId != event['entity_id'] ||
        orderNumber is! String || orderNumber.isEmpty ||
        !['dine_in', 'takeaway', 'delivery'].contains(orderType) ||
        subtotal is! int || subtotal < 0 ||
        tax is! int || tax < 0 ||
        total is! int || total != subtotal + tax ||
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
      itemRows.add({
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
          row['subtotal_paise'] == subtotal &&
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
        'id',
        'sku_snapshot',
        'item_name_snapshot',
        'quantity_milli',
        'unit_price_paise',
        'tax_rate_basis_points',
        'discount_paise',
        'line_total_paise',
        'notes',
        'created_at_utc_ms',
      ];
      final priorById = {
        for (final item in priorItems) item['id'] as String: item,
      };
      final sameItems = priorItems.length == itemRows.length &&
          itemRows.every((incoming) {
            final priorItem = priorById[incoming['id']];
            return priorItem != null &&
                snapshotFields.every(
                  (field) => priorItem[field] == incoming[field],
                );
          });
      if (!sameOrder || !sameItems) {
        throw StateError(
          'Incoming order conflicts with an existing master order or source terminal.',
        );
      }
      return;
    }

    final now = DateTime.now().toUtc().millisecondsSinceEpoch;
    await txn.insert('orders', {
      'id': orderId,
      'order_number': orderNumber,
      'order_type': orderType,
      // Table IDs are also local to a device; don't attach an unrelated master table.
      'table_id': null,
      'customer_name': null,
      'customer_phone': null,
      'status': 'placed',
      'payment_status': 'unpaid',
      'subtotal_paise': subtotal,
      'discount_paise': 0,
      'tax_paise': tax,
      'total_paise': total,
      'notes': null,
      'idempotency_key': 'sync:$sourceDeviceId:$orderId',
      'device_id': sourceDeviceId,
      'created_by_user_id': null,
      'created_at_utc_ms': createdAt,
      'updated_at_utc_ms': now,
      'synced_at_utc_ms': now,
    });
    for (final item in itemRows) {
      await txn.insert('order_items', item);
    }

    final ticketId = _id();
    await txn.insert('kot_tickets', {
      'id': ticketId,
      'order_id': orderId,
      'ticket_number': 'KOT-$orderNumber',
      'status': 'queued',
      'created_at_utc_ms': createdAt,
      'updated_at_utc_ms': now,
    });
    for (final item in itemRows) {
      await txn.insert('kot_items', {
        'id': _id(),
        'kot_ticket_id': ticketId,
        'order_item_id': item['id'],
        'quantity_milli': item['quantity_milli'],
        'status': 'queued',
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
).hasMatch(email))) ||
        (gstin != null && (gstin is! String ||
          !RegExp(r'^[0-9A-Z]{15}    Transaction txn,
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
      final orders = await txn.query('orders',
        where: 'id = ? AND device_id = ?',
        whereArgs: [referenceId, sourceDeviceId], limit: 1);
      if (orders.isEmpty) {
        throw StateError('Sale stock movement references an order not synchronized by this terminal.');
      }
      final order = orders.single;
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
          throw StateError('Sale stock can be restored only after its order is cancelled.');
        }
        final localItemId = incomingKey.substring('sale-void:$referenceId:'.length);
        if (localItemId.isEmpty) {
          throw const FormatException('Sale void idempotency key is invalid.');
        }
        final originalSale = await txn.query('stock_movements',
          where: 'idempotency_key = ?',
          whereArgs: ['sync:$sourceDeviceId:sale:$referenceId:$localItemId'],
          limit: 1);
        if (originalSale.isEmpty ||
            originalSale.single['movement_type'] != 'sale' ||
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
        !['completed', 'cancelled'].contains(status) ||
        updatedAt is! int || updatedAt <= 0 ||
        payload.keys.any((key) =>
            !['id', 'status', 'updated_at_utc_ms'].contains(key))) {
      throw const FormatException('Order lifecycle payload is missing valid required fields.');
    }

    final rows = await txn.query(
      'orders',
      where: 'id = ? AND device_id = ?',
      whereArgs: [orderId, sourceDeviceId],
      limit: 1,
    );
    if (rows.isEmpty) {
      throw StateError('Order lifecycle update references an order that has not been synchronized by this terminal.');
    }
    final order = rows.single;
    final current = order['status'] as String;
    if (current == status) return;

    if (status == 'completed') {
      if (current != 'served' || order['payment_status'] != 'paid') {
        throw StateError('An order can be completed only after it is served and fully paid.');
      }
    } else if (current == 'served' || current == 'completed' ||
        current == 'cancelled' || order['payment_status'] != 'unpaid') {
      throw StateError('An order cannot be cancelled in its current state.');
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
    final subtotal = payload['subtotal_paise'];
    final tax = payload['tax_paise'];
    final total = payload['total_paise'];
    final createdAt = payload['created_at_utc_ms'];
    final rawItems = payload['items'];

    if (orderId is! String || orderId.isEmpty ||
        orderId != event['entity_id'] ||
        orderNumber is! String || orderNumber.isEmpty ||
        !['dine_in', 'takeaway', 'delivery'].contains(orderType) ||
        subtotal is! int || subtotal < 0 ||
        tax is! int || tax < 0 ||
        total is! int || total != subtotal + tax ||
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
      itemRows.add({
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
          row['subtotal_paise'] == subtotal &&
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
        'id',
        'sku_snapshot',
        'item_name_snapshot',
        'quantity_milli',
        'unit_price_paise',
        'tax_rate_basis_points',
        'discount_paise',
        'line_total_paise',
        'notes',
        'created_at_utc_ms',
      ];
      final priorById = {
        for (final item in priorItems) item['id'] as String: item,
      };
      final sameItems = priorItems.length == itemRows.length &&
          itemRows.every((incoming) {
            final priorItem = priorById[incoming['id']];
            return priorItem != null &&
                snapshotFields.every(
                  (field) => priorItem[field] == incoming[field],
                );
          });
      if (!sameOrder || !sameItems) {
        throw StateError(
          'Incoming order conflicts with an existing master order or source terminal.',
        );
      }
      return;
    }

    final now = DateTime.now().toUtc().millisecondsSinceEpoch;
    await txn.insert('orders', {
      'id': orderId,
      'order_number': orderNumber,
      'order_type': orderType,
      // Table IDs are also local to a device; don't attach an unrelated master table.
      'table_id': null,
      'customer_name': null,
      'customer_phone': null,
      'status': 'placed',
      'payment_status': 'unpaid',
      'subtotal_paise': subtotal,
      'discount_paise': 0,
      'tax_paise': tax,
      'total_paise': total,
      'notes': null,
      'idempotency_key': 'sync:$sourceDeviceId:$orderId',
      'device_id': sourceDeviceId,
      'created_by_user_id': null,
      'created_at_utc_ms': createdAt,
      'updated_at_utc_ms': now,
      'synced_at_utc_ms': now,
    });
    for (final item in itemRows) {
      await txn.insert('order_items', item);
    }

    final ticketId = _id();
    await txn.insert('kot_tickets', {
      'id': ticketId,
      'order_id': orderId,
      'ticket_number': 'KOT-$orderNumber',
      'status': 'queued',
      'created_at_utc_ms': createdAt,
      'updated_at_utc_ms': now,
    });
    for (final item in itemRows) {
      await txn.insert('kot_items', {
        'id': _id(),
        'kot_ticket_id': ticketId,
        'order_item_id': item['id'],
        'quantity_milli': item['quantity_milli'],
        'status': 'queued',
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
).hasMatch(gstin))) ||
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
    // Supplier events may arrive after their purchase when event timestamps tie.
    // Keep the receipt pending rather than permanently rejecting valid data.
    final suppliers = await txn.query('suppliers',
      where: 'id = ? AND is_active = 1', whereArgs: [supplierId], limit: 1);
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
      'idempotency_key': 'sync:' + (event['source_device_id'] as String) +
          ':' + (event['idempotency_key'] as String),
      'received_by_user_id': null, 'received_at_utc_ms': receivedAt,
    });
    for (final line in resolvedItems) {
      await txn.insert('purchase_items', {
        'id': (event['source_device_id'] as String) + ':' + (line['id'] as String),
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
      final orders = await txn.query('orders',
        where: 'id = ? AND device_id = ?',
        whereArgs: [referenceId, sourceDeviceId], limit: 1);
      if (orders.isEmpty) {
        throw StateError('Sale stock movement references an order not synchronized by this terminal.');
      }
      final order = orders.single;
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
          throw StateError('Sale stock can be restored only after its order is cancelled.');
        }
        final localItemId = incomingKey.substring('sale-void:$referenceId:'.length);
        if (localItemId.isEmpty) {
          throw const FormatException('Sale void idempotency key is invalid.');
        }
        final originalSale = await txn.query('stock_movements',
          where: 'idempotency_key = ?',
          whereArgs: ['sync:$sourceDeviceId:sale:$referenceId:$localItemId'],
          limit: 1);
        if (originalSale.isEmpty ||
            originalSale.single['movement_type'] != 'sale' ||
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
        !['completed', 'cancelled'].contains(status) ||
        updatedAt is! int || updatedAt <= 0 ||
        payload.keys.any((key) =>
            !['id', 'status', 'updated_at_utc_ms'].contains(key))) {
      throw const FormatException('Order lifecycle payload is missing valid required fields.');
    }

    final rows = await txn.query(
      'orders',
      where: 'id = ? AND device_id = ?',
      whereArgs: [orderId, sourceDeviceId],
      limit: 1,
    );
    if (rows.isEmpty) {
      throw StateError('Order lifecycle update references an order that has not been synchronized by this terminal.');
    }
    final order = rows.single;
    final current = order['status'] as String;
    if (current == status) return;

    if (status == 'completed') {
      if (current != 'served' || order['payment_status'] != 'paid') {
        throw StateError('An order can be completed only after it is served and fully paid.');
      }
    } else if (current == 'served' || current == 'completed' ||
        current == 'cancelled' || order['payment_status'] != 'unpaid') {
      throw StateError('An order cannot be cancelled in its current state.');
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
    final subtotal = payload['subtotal_paise'];
    final tax = payload['tax_paise'];
    final total = payload['total_paise'];
    final createdAt = payload['created_at_utc_ms'];
    final rawItems = payload['items'];

    if (orderId is! String || orderId.isEmpty ||
        orderId != event['entity_id'] ||
        orderNumber is! String || orderNumber.isEmpty ||
        !['dine_in', 'takeaway', 'delivery'].contains(orderType) ||
        subtotal is! int || subtotal < 0 ||
        tax is! int || tax < 0 ||
        total is! int || total != subtotal + tax ||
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
      itemRows.add({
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
          row['subtotal_paise'] == subtotal &&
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
        'id',
        'sku_snapshot',
        'item_name_snapshot',
        'quantity_milli',
        'unit_price_paise',
        'tax_rate_basis_points',
        'discount_paise',
        'line_total_paise',
        'notes',
        'created_at_utc_ms',
      ];
      final priorById = {
        for (final item in priorItems) item['id'] as String: item,
      };
      final sameItems = priorItems.length == itemRows.length &&
          itemRows.every((incoming) {
            final priorItem = priorById[incoming['id']];
            return priorItem != null &&
                snapshotFields.every(
                  (field) => priorItem[field] == incoming[field],
                );
          });
      if (!sameOrder || !sameItems) {
        throw StateError(
          'Incoming order conflicts with an existing master order or source terminal.',
        );
      }
      return;
    }

    final now = DateTime.now().toUtc().millisecondsSinceEpoch;
    await txn.insert('orders', {
      'id': orderId,
      'order_number': orderNumber,
      'order_type': orderType,
      // Table IDs are also local to a device; don't attach an unrelated master table.
      'table_id': null,
      'customer_name': null,
      'customer_phone': null,
      'status': 'placed',
      'payment_status': 'unpaid',
      'subtotal_paise': subtotal,
      'discount_paise': 0,
      'tax_paise': tax,
      'total_paise': total,
      'notes': null,
      'idempotency_key': 'sync:$sourceDeviceId:$orderId',
      'device_id': sourceDeviceId,
      'created_by_user_id': null,
      'created_at_utc_ms': createdAt,
      'updated_at_utc_ms': now,
      'synced_at_utc_ms': now,
    });
    for (final item in itemRows) {
      await txn.insert('order_items', item);
    }

    final ticketId = _id();
    await txn.insert('kot_tickets', {
      'id': ticketId,
      'order_id': orderId,
      'ticket_number': 'KOT-$orderNumber',
      'status': 'queued',
      'created_at_utc_ms': createdAt,
      'updated_at_utc_ms': now,
    });
    for (final item in itemRows) {
      await txn.insert('kot_items', {
        'id': _id(),
        'kot_ticket_id': ticketId,
        'order_item_id': item['id'],
        'quantity_milli': item['quantity_milli'],
        'status': 'queued',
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
