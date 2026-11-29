import 'dart:convert';
import 'dart:math';

import 'package:sqflite/sqflite.dart';

import 'app_database.dart';

/// Applies durable inbox events to the master's business tables.
///
/// Order creation, payment capture, and kitchen-ticket status updates are
/// applied transactionally. Unknown event types are rejected explicitly.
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
        await db.transaction((txn) async {
          final current = await txn.query('sync_inbox',
            where: "id = ? AND status = 'received'",
            whereArgs: [row['id']], limit: 1);
          if (current.isEmpty) return;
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
            case 'kot_ticket':
              await _applyKotStatus(txn, event, decoded);
              break;
            default:
              throw const FormatException('Unsupported sync event type.');
          }
          await txn.update('sync_inbox', {
            'status': 'processed',
            'processed_at_utc_ms': DateTime.now().toUtc().millisecondsSinceEpoch,
            'last_error': null,
          }, where: 'id = ?', whereArgs: [event['id']]);
        });
        processed++;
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
      if (row['id'] != paymentId || row['order_id'] != orderId ||
          row['payment_method'] != method || row['amount_paise'] != amount ||
          row['device_id'] != sourceDeviceId) {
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
  Future<void> _applyOrder(
    Transaction txn,
    Map<String, Object?> event,
    Map<String, dynamic> payload,
  ) async {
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

    final existing = await txn.query('orders',
      where: 'id = ? OR idempotency_key = ?',
      whereArgs: [orderId, 'sync:$sourceDeviceId:$orderId'], limit: 1);
    if (existing.isNotEmpty) {
      // A replay after a lost acknowledgement is safe only if it is the same
      // order identity. Conflicting reuse is rejected.
      final row = existing.single;
      if (row['id'] != orderId || row['total_paise'] != total) {
        throw StateError('Incoming order conflicts with an existing master order.');
      }
      return;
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
