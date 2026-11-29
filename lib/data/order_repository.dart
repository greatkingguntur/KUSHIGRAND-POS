import 'dart:convert';
import 'dart:math';

import 'package:sqflite/sqflite.dart';

import 'app_database.dart';
import 'auth_repository.dart';

class OrderLineInput {
  const OrderLineInput({required this.menuItemId, required this.quantityMilli, this.notes});
  final String menuItemId;
  /// 1000 = one item; 1500 = one and a half.
  final int quantityMilli;
  final String? notes;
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

  Future<CreatedOrder> createOrder({
    required AuthSession actor,
    required String idempotencyKey,
    required String orderType,
    required List<OrderLineInput> lines,
    String? tableId,
    String? customerName,
    String? customerPhone,
    String? notes,
  }) async {
    final key = idempotencyKey.trim();
    if (key.isEmpty) throw ArgumentError('An idempotency key is required.');
    if (!['dine_in', 'takeaway', 'delivery'].contains(orderType)) throw ArgumentError('Invalid order type.');
    if (lines.isEmpty) throw ArgumentError('Add at least one item.');
    if (lines.any((line) => line.quantityMilli <= 0)) throw ArgumentError('Item quantities must be greater than zero.');

    final db = await _database.database;
    return db.transaction((txn) async {
      await _requireActiveActor(txn, actor);
      final prior = await txn.query('orders', where: 'idempotency_key = ?', whereArgs: [key], limit: 1);
      if (prior.isNotEmpty) {
        final row = prior.single;
        return CreatedOrder(id: row['id'] as String, orderNumber: row['order_number'] as String,
          totalPaise: row['total_paise'] as int, reused: true);
      }

      final deviceId = await _localDeviceId(txn);
      final now = _now();
      final orderId = _id();
      final orderNumber = 'KG-${DateTime.fromMillisecondsSinceEpoch(now, isUtc: true).toLocal().year.toString().padLeft(4, '0')}${DateTime.fromMillisecondsSinceEpoch(now, isUtc: true).toLocal().month.toString().padLeft(2, '0')}${DateTime.fromMillisecondsSinceEpoch(now, isUtc: true).toLocal().day.toString().padLeft(2, '0')}-${now.toString().substring(now.toString().length - 6)}';

      var subtotal = 0;
      var taxTotal = 0;
      final snapshots = <Map<String, Object?>>[];
      for (final line in lines) {
        final menuRows = await txn.query('menu_items',
          where: 'id = ? AND is_available = 1 AND needs_review = 0',
          whereArgs: [line.menuItemId], limit: 1);
        if (menuRows.isEmpty) throw StateError('A selected menu item is unavailable or requires owner review.');
        final menu = menuRows.single;
        final unitPrice = menu['price_paise'] as int;
        final taxRate = menu['tax_rate_basis_points'] as int;
        final base = _roundDiv(unitPrice * line.quantityMilli, 1000);
        final tax = _roundDiv(base * taxRate, 10000);
        subtotal += base;
        taxTotal += tax;
        snapshots.add({
          'id': _id(),
          'menu_item_id': line.menuItemId,
          'item_name_snapshot': menu['name'] as String,
          'quantity_milli': line.quantityMilli,
          'unit_price_paise': unitPrice,
          'tax_rate_basis_points': taxRate,
          'discount_paise': 0,
          'line_total_paise': base + tax,
          'notes': line.notes?.trim().isEmpty ?? true ? null : line.notes!.trim(),
          'created_at_utc_ms': now,
        });
      }
      final total = subtotal + taxTotal;
      await txn.insert('orders', {
        'id': orderId, 'order_number': orderNumber, 'order_type': orderType,
        'table_id': tableId, 'customer_name': customerName?.trim(), 'customer_phone': customerPhone?.trim(),
        'status': 'placed', 'payment_status': 'unpaid', 'subtotal_paise': subtotal,
        'discount_paise': 0, 'tax_paise': taxTotal, 'total_paise': total,
        'notes': notes?.trim(), 'idempotency_key': key, 'device_id': deviceId,
        'created_by_user_id': actor.user.id, 'created_at_utc_ms': now, 'updated_at_utc_ms': now,
      });
      for (final snapshot in snapshots) {
        await txn.insert('order_items', {'order_id': orderId, ...snapshot});
      }

      final ticketId = _id();
      final ticketNumber = 'KOT-$orderNumber';
      await txn.insert('kot_tickets', {
        'id': ticketId, 'order_id': orderId, 'ticket_number': ticketNumber,
        'status': 'queued', 'created_at_utc_ms': now, 'updated_at_utc_ms': now,
      });
      for (var i = 0; i < snapshots.length; i++) {
        await txn.insert('kot_items', {
          'id': _id(), 'kot_ticket_id': ticketId,
          'order_item_id': snapshots[i]['id'], 'quantity_milli': snapshots[i]['quantity_milli'],
          'status': 'queued',
        });
      }
      final payload = jsonEncode({
        'id': orderId, 'order_number': orderNumber, 'order_type': orderType,
        'table_id': tableId, 'subtotal_paise': subtotal, 'tax_paise': taxTotal,
        'total_paise': total, 'created_at_utc_ms': now, 'items': snapshots,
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

  Future<String> recordPayment({
    required AuthSession actor,
    required String orderId,
    required String idempotencyKey,
    required String method,
    required int amountPaise,
    String? referenceNumber,
  }) async {
    final key = idempotencyKey.trim();
    if (key.isEmpty) throw ArgumentError('An idempotency key is required.');
    if (!['cash', 'upi', 'card', 'other'].contains(method)) throw ArgumentError('Invalid payment method.');
    if (amountPaise <= 0) throw ArgumentError('Payment amount must be greater than zero.');
    final db = await _database.database;
    return db.transaction((txn) async {
      await _requireActiveActor(txn, actor);
      final prior = await txn.query('payments', where: 'idempotency_key = ?', whereArgs: [key], limit: 1);
      if (prior.isNotEmpty) {
        final row = prior.single;
        if (row['order_id'] != orderId || row['payment_method'] != method || row['amount_paise'] != amountPaise) {
          throw StateError('This payment idempotency key was already used for a different payment.');
        }
        return row['id'] as String;
      }
      final orders = await txn.query('orders', where: 'id = ?', whereArgs: [orderId], limit: 1);
      if (orders.isEmpty) throw StateError('Order not found.');
      final order = orders.single;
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
          'amount_paise': amountPaise, 'reference_number': referenceNumber, 'created_at_utc_ms': now}),
        'idempotency_key': 'payment:$key', 'status': 'pending', 'attempt_count': 0,
        'created_at_utc_ms': now, 'updated_at_utc_ms': now,
      });
      await txn.insert('audit_logs', {
        'id': _id(), 'actor_user_id': actor.user.id, 'action': 'payment_captured',
        'entity_type': 'payment', 'entity_id': paymentId,
        'details_json': jsonEncode({'order_id': orderId, 'amount_paise': amountPaise, 'method': method}),
        'created_at_utc_ms': now,
      });
      return paymentId;
    });
  }

  Future<List<Map<String, Object?>>> getOrders({String? status}) async {
    final db = await _database.database;
    return db.query('orders', where: status == null ? null : 'status = ?',
      whereArgs: status == null ? null : [status], orderBy: 'created_at_utc_ms DESC');
  }

  Future<List<Map<String, Object?>>> getOrderItems(String orderId) async {
    return (await _database.database).query('order_items', where: 'order_id = ?',
      whereArgs: [orderId], orderBy: 'created_at_utc_ms ASC');
  }
}
