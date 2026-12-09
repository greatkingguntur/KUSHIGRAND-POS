// ignore_for_file: prefer_interpolation_to_compose_strings, curly_braces_in_flow_control_structures
import 'dart:convert';
import 'dart:math';
import 'package:sqflite/sqflite.dart';
import 'app_database.dart';
import 'auth_repository.dart';

class SplitBillLineInput {
  const SplitBillLineInput({required this.orderItemId, required this.quantityMilli});
  final String orderItemId;
  final int quantityMilli;
}

/// Atomic split allocation and bill-level payment operations. Monetary values
/// are integer paise; each source item is allocated exactly once.
class AdvancedBillingRepository {
  AdvancedBillingRepository(this.database);
  final AppDatabase database;

  static String _id() {
    final r = Random.secure();
    return List.generate(32, (_) => r.nextInt(16).toRadixString(16)).join();
  }
  static int _now() => DateTime.now().toUtc().millisecondsSinceEpoch;
  static int _roundDiv(int n, int d) => (n + d ~/ 2) ~/ d;

  Future<void> _actor(Transaction txn, AuthSession actor) async {
    final rows = await txn.query('users', columns: ['is_active'],
      where: 'id = ?', whereArgs: [actor.user.id], limit: 1);
    if (rows.isEmpty || rows.single['is_active'] != 1) {
      throw const AuthException('Your account is inactive. Sign in again.');
    }
  }

  Future<List<Map<String, Object?>>> createSplitBills({
    required AuthSession actor,
    required String orderId,
    required String idempotencyKey,
    required List<List<SplitBillLineInput>> bills,
  }) async {
    final key = idempotencyKey.trim();
    if (key.isEmpty) throw ArgumentError('A split-bill idempotency key is required.');
    if (bills.length < 2 || bills.any((b) => b.isEmpty) ||
        bills.expand((b) => b).any((l) => l.quantityMilli <= 0)) {
      throw ArgumentError('Provide at least two non-empty bills with positive quantities.');
    }
    final db = await database.database;
    if (!actor.can(PosPermission.collectPayments)) {
      throw const AuthException('You do not have permission to split bills.');
    }
    return db.transaction((txn) async {
      await _actor(txn, actor);
      final orders = await txn.query('orders', where: 'id = ?', whereArgs: [orderId], limit: 1);
      if (orders.isEmpty) throw StateError('Order not found.');
      if (orders.single['status'] == 'cancelled' || orders.single['payment_status'] == 'refunded') {
        throw StateError('This order cannot be split in its current state.');
      }
      final prior = await txn.query('split_bills', where: 'idempotency_key LIKE ?',
        whereArgs: [key + ':%'], orderBy: 'created_at_utc_ms ASC');
      if (prior.isNotEmpty) {
        if (prior.length != bills.length) throw StateError('Split idempotency key was reused with a different number of bills.');
        for (var i = 0; i < bills.length; i++) {
          final saved = prior[i];
          if (saved['order_id'] != orderId) throw StateError('Split idempotency key belongs to another order.');
          if (saved['idempotency_key'] != key + ':' + i.toString()) {
            throw StateError('Split idempotency key does not match the original bill allocation.');
          }
          final savedItems = await txn.query('split_bill_items',
            where: 'split_bill_id = ?', whereArgs: [saved['id']]);
          final expected = bills[i].map((x) => x.orderItemId + ':' + x.quantityMilli.toString()).toList()..sort();
          final actual = savedItems.map((x) => (x['order_item_id'] as String) + ':' + (x['quantity_milli'] as int).toString()).toList()..sort();
          if (jsonEncode(expected) != jsonEncode(actual)) {
            throw StateError('Split idempotency key was reused with different item quantities.');
          }
        }
        return prior;
      }
      final priorPayments = await txn.query('payments',
        where: "order_id = ? AND status = 'captured'", whereArgs: [orderId], limit: 1);
      if (priorPayments.isNotEmpty) {
        throw StateError('Split the order before accepting its first payment.');
      }

      final sourceItems = await txn.query('order_items', where: 'order_id = ?', whereArgs: [orderId]);
      if (sourceItems.isEmpty) throw StateError('Order has no items.');
      final byId = {for (final item in sourceItems) item['id'] as String: item};
      final quantities = <String, int>{};
      for (final bill in bills) {
        for (final line in bill) {
          if (!byId.containsKey(line.orderItemId)) throw ArgumentError('Split contains an item outside this order.');
          quantities.update(line.orderItemId, (v) => v + line.quantityMilli, ifAbsent: () => line.quantityMilli);
        }
      }
      for (final item in sourceItems) {
        final id = item['id'] as String;
        if (quantities[id] != item['quantity_milli']) {
          throw ArgumentError('Allocate the full quantity of every order item exactly once.');
        }
      }
      if (quantities.length != sourceItems.length) throw ArgumentError('Every order item must be allocated.');

      final remainingQty = {for (final x in sourceItems) x['id'] as String: x['quantity_milli'] as int};
      final remainingAmount = {for (final x in sourceItems) x['id'] as String: x['line_total_paise'] as int};
      final grossByBill = <int>[];
      final previewQty = Map<String, int>.from(remainingQty);
      final previewAmount = Map<String, int>.from(remainingAmount);
      for (final group in bills) {
        var gross = 0;
        for (final line in group) {
          final qLeft = previewQty[line.orderItemId]!;
          final aLeft = previewAmount[line.orderItemId]!;
          final amount = line.quantityMilli == qLeft ? aLeft : _roundDiv(aLeft * line.quantityMilli, qLeft);
          previewQty[line.orderItemId] = qLeft - line.quantityMilli;
          previewAmount[line.orderItemId] = aLeft - amount;
          gross += amount;
        }
        grossByBill.add(gross);
      }
      final grossTotal = grossByBill.fold<int>(0, (sum, value) => sum + value);
      final discountTotal = orders.single['discount_paise'] as int? ?? 0;
      final serviceTotal = orders.single['service_charge_paise'] as int? ?? 0;
      final subtotal = orders.single['subtotal_paise'] as int;
      final adjustedTax = orders.single['tax_paise'] as int;
      final taxAdjustmentTotal = grossTotal - subtotal - adjustedTax;
      final expectedOrderTotal = subtotal - discountTotal + adjustedTax + serviceTotal;
      if (discountTotal > grossTotal || taxAdjustmentTotal < 0 ||
          expectedOrderTotal != orders.single['total_paise']) {
        throw StateError('Order adjustments do not reconcile with item totals.');
      }
      final discounts = <int>[];
      final taxAdjustments = <int>[];
      final services = <int>[];
      var discountRemaining = discountTotal;
      var taxAdjustmentRemaining = taxAdjustmentTotal;
      var serviceRemaining = serviceTotal;
      for (var i = 0; i < bills.length; i++) {
        final isLast = i == bills.length - 1;
        final discount = isLast ? discountRemaining :
          (grossTotal == 0 ? 0 : _roundDiv(discountTotal * grossByBill[i], grossTotal));
        final taxAdjustment = isLast ? taxAdjustmentRemaining :
          (grossTotal == 0 ? 0 : _roundDiv(taxAdjustmentTotal * grossByBill[i], grossTotal));
        final service = isLast ? serviceRemaining :
          (grossTotal == 0 ? 0 : _roundDiv(serviceTotal * grossByBill[i], grossTotal));
        discounts.add(discount);
        taxAdjustments.add(taxAdjustment);
        services.add(service);
        discountRemaining -= discount;
        taxAdjustmentRemaining -= taxAdjustment;
        serviceRemaining -= service;
      }
      final now = _now();
      final result = <Map<String, Object?>>[];
      for (var i = 0; i < bills.length; i++) {
        final billId = _id();
        var total = 0;
        final itemRows = <Map<String, Object?>>[];
        for (final line in bills[i]) {
          final qLeft = remainingQty[line.orderItemId]!;
          final aLeft = remainingAmount[line.orderItemId]!;
          final amount = line.quantityMilli == qLeft ? aLeft : _roundDiv(aLeft * line.quantityMilli, qLeft);
          remainingQty[line.orderItemId] = qLeft - line.quantityMilli;
          remainingAmount[line.orderItemId] = aLeft - amount;
          total += amount;
          itemRows.add({'id': _id(), 'split_bill_id': billId, 'order_item_id': line.orderItemId,
            'quantity_milli': line.quantityMilli, 'line_total_paise': amount});
        }
        final billKey = key + ':' + i.toString();
        final billDiscount = discounts[i];
        final billTaxAdjustment = taxAdjustments[i];
        final billService = services[i];
        final adjustedTotal = total - billDiscount - billTaxAdjustment + billService;
        final bill = <String, Object?>{'id': billId, 'order_id': orderId,
          'bill_number': (orders.single['order_number'] as String) + '-B' + (i + 1).toString().padLeft(2, '0'),
          'total_paise': adjustedTotal, 'discount_paise': billDiscount,
          'tax_adjustment_paise': billTaxAdjustment,
          'service_charge_paise': billService, 'status': 'open', 'idempotency_key': billKey,
          'created_at_utc_ms': now};
        await txn.insert('split_bills', bill);
        for (final row in itemRows) { await txn.insert('split_bill_items', row); }
        await txn.insert('sync_queue', {'id': _id(), 'entity_type': 'split_bill',
          'entity_id': billId, 'operation': 'upsert',
          'payload_json': jsonEncode({...bill, 'items': itemRows.map((x) => {
            'id': x['id'], 'order_item_id': x['order_item_id'],
            'quantity_milli': x['quantity_milli'], 'line_total_paise': x['line_total_paise'],
          }).toList()}),
          'idempotency_key': 'split-bill:' + billKey, 'status': 'pending',
          'attempt_count': 0, 'created_at_utc_ms': now + i, 'updated_at_utc_ms': now});
        result.add(bill);
      }
      await txn.insert('audit_logs', {'id': _id(), 'actor_user_id': actor.user.id,
        'action': 'order_split_into_bills', 'entity_type': 'order', 'entity_id': orderId,
        'details_json': jsonEncode({'bill_ids': result.map((x) => x['id']).toList()}),
        'created_at_utc_ms': now});
      return result;
    });
  }

  Future<void> _requireReadPermission(
    AuthSession actor, {bool allowPaymentCollection = false}
  ) async {
    if (!actor.can(PosPermission.viewBillAmounts) &&
        !(allowPaymentCollection && actor.can(PosPermission.collectPayments))) {
      throw const AuthException('You do not have permission to view bill details.');
    }
    final db = await database.database;
    final users = await db.query('users', columns: ['is_active'],
      where: 'id = ?', whereArgs: [actor.user.id], limit: 1);
    if (users.isEmpty || users.single['is_active'] != 1) {
      throw const AuthException('Your account is inactive. Sign in again.');
    }
  }

  Future<List<Map<String, Object?>>> getSplitBills(
    String orderId, {required AuthSession actor}
  ) async {
    await _requireReadPermission(actor, allowPaymentCollection: true);
    return (await database.database).query('split_bills', where: 'order_id = ?',
      whereArgs: [orderId], orderBy: 'created_at_utc_ms ASC, bill_number ASC');
  }

  Future<List<Map<String, Object?>>> getSplitBillItems(
    String billId, {required AuthSession actor}
  ) async {
    await _requireReadPermission(actor);
    final db = await database.database;
    final rows = await db.rawQuery('''
      SELECT sbi.*, oi.item_name_snapshot, oi.unit_price_paise, oi.tax_rate_basis_points,
        oi.notes, oi.id AS source_order_item_id
      FROM split_bill_items sbi JOIN order_items oi ON oi.id = sbi.order_item_id
      WHERE sbi.split_bill_id = ? ORDER BY oi.created_at_utc_ms
    ''', [billId]);
    final result = <Map<String, Object?>>[];
    for (final row in rows) {
      final modifiers = await db.query('order_item_modifiers',
        where: 'order_item_id = ?', whereArgs: [row['source_order_item_id']],
        orderBy: 'created_at_utc_ms ASC, id ASC');
      result.add({...row, 'modifiers': modifiers});
    }
    return result;
  }

  Future<int> getBillPaidPaise(String billId, {required AuthSession actor}) async {
    await _requireReadPermission(actor, allowPaymentCollection: true);
    final db = await database.database;
    final rows = await db.rawQuery(
      "SELECT COALESCE(SUM(amount_paise), 0) AS paid FROM payments WHERE bill_id = ? AND status = 'captured'",
      [billId]);
    return rows.single['paid'] as int;
  }

  Future<List<Map<String, Object?>>> getBillPayments(
    String billId, {required AuthSession actor}
  ) async {
    await _requireReadPermission(actor);
    return (await database.database).query('payments', where: 'bill_id = ?',
      whereArgs: [billId], orderBy: 'created_at_utc_ms ASC');
  }

  Future<String> recordBillPayment({
    required AuthSession actor, required String billId, required String idempotencyKey,
    required String method, required int amountPaise, String? referenceNumber,
  }) async {
    final key = idempotencyKey.trim();
    if (key.isEmpty || amountPaise <= 0) throw ArgumentError('A key and positive payment amount are required.');
    if (!['cash', 'upi', 'card', 'other'].contains(method)) throw ArgumentError('Unsupported payment method.');
    final db = await database.database;
    return db.transaction((txn) async {
      await _actor(txn, actor);
      if (!actor.can(PosPermission.collectPayments)) {
        throw const AuthException('You do not have permission to collect payments.');
      }
      final prior = await txn.query('payments', where: 'idempotency_key = ?', whereArgs: [key], limit: 1);
      if (prior.isNotEmpty) {
        final p = prior.single;
        if (p['bill_id'] != billId || p['payment_method'] != method || p['amount_paise'] != amountPaise ||
            (p['reference_number'] as String?)?.trim() != referenceNumber?.trim()) {
          throw StateError('Payment idempotency key was reused with different details.');
        }
        return p['id'] as String;
      }
      final bills = await txn.query('split_bills', where: 'id = ?', whereArgs: [billId], limit: 1);
      if (bills.isEmpty || bills.single['status'] != 'open') throw StateError('Open split bill not found.');
      final bill = bills.single;
      final orderId = bill['order_id'] as String;
      final orders = await txn.query('orders', where: 'id = ?', whereArgs: [orderId], limit: 1);
      if (orders.isEmpty) throw StateError('Parent order not found.');
      if (orders.single['status'] == 'cancelled' || orders.single['payment_status'] == 'refunded') {
        throw StateError('This order cannot accept payment.');
      }
      final billPaid = (await txn.rawQuery(
        "SELECT COALESCE(SUM(amount_paise),0) AS n FROM payments WHERE bill_id = ? AND status = 'captured'", [billId])).single['n'] as int;
      final orderPaid = (await txn.rawQuery(
        "SELECT COALESCE(SUM(amount_paise),0) AS n FROM payments WHERE order_id = ? AND status = 'captured'", [orderId])).single['n'] as int;
      if (amountPaise > (bill['total_paise'] as int) - billPaid ||
          amountPaise > (orders.single['total_paise'] as int) - orderPaid) {
        throw ArgumentError('Payment exceeds the outstanding bill or order balance.');
      }
      var devices = await txn.query('devices', columns: ['id'], where: 'is_active = 1', limit: 1);
      var deviceId = devices.isEmpty ? _id() : devices.single['id'] as String;
      if (devices.isEmpty) {
        await txn.insert('devices', {'id': deviceId, 'device_name': 'This device', 'device_role': 'master',
          'is_active': 1, 'last_seen_utc_ms': _now(), 'created_at_utc_ms': _now()});
      }
      final now = _now();
      final paymentId = _id();
      await txn.insert('payments', {'id': paymentId, 'order_id': orderId, 'bill_id': billId,
        'payment_method': method, 'amount_paise': amountPaise, 'reference_number': referenceNumber?.trim(),
        'status': 'captured', 'idempotency_key': key, 'device_id': deviceId, 'created_at_utc_ms': now});
      final nextBillPaid = billPaid + amountPaise;
      await txn.update('split_bills', {'status': nextBillPaid == bill['total_paise'] ? 'paid' : 'open'},
        where: 'id = ?', whereArgs: [billId]);
      final nextOrderPaid = orderPaid + amountPaise;
      await txn.update('orders', {'payment_status': nextOrderPaid == orders.single['total_paise'] ? 'paid' : 'partial',
        'updated_at_utc_ms': now}, where: 'id = ?', whereArgs: [orderId]);
      await txn.insert('sync_queue', {'id': _id(), 'entity_type': 'payment', 'entity_id': paymentId,
        'operation': 'upsert', 'payload_json': jsonEncode({'id': paymentId, 'order_id': orderId,
          'bill_id': billId, 'method': method, 'amount_paise': amountPaise,
          'reference_number': referenceNumber?.trim(), 'created_at_utc_ms': now}),
        'idempotency_key': 'payment:' + key, 'status': 'pending', 'attempt_count': 0,
        'created_at_utc_ms': now, 'updated_at_utc_ms': now});
      await txn.insert('audit_logs', {'id': _id(), 'actor_user_id': actor.user.id,
        'action': 'bill_payment_captured', 'entity_type': 'payment', 'entity_id': paymentId,
        'details_json': jsonEncode({'order_id': orderId, 'bill_id': billId, 'amount_paise': amountPaise, 'method': method}),
        'created_at_utc_ms': now});
      return paymentId;
    });
  }
  Future<void> recordReceiptPrint({
    required AuthSession actor,
    required String orderId,
    required String format,
    String? billId,
    required String idempotencyKey,
  }) async {
    if (!['pdf', 'thermal'].contains(format)) throw ArgumentError('Unsupported receipt format.');
    if (idempotencyKey.trim().isEmpty) throw ArgumentError('Receipt print key is required.');
    final db = await database.database;
    await db.transaction((txn) async {
      await _actor(txn, actor);
      if (!actor.can(PosPermission.viewBillAmounts)) {
        throw const AuthException('You do not have permission to print receipts.');
      }
      final orders = await txn.query('orders', columns: ['id'],
        where: 'id = ?', whereArgs: [orderId], limit: 1);
      if (orders.isEmpty) throw StateError('Receipt order not found.');
      if (billId != null) {
        final bills = await txn.query('split_bills', columns: ['id'],
          where: 'id = ? AND order_id = ?', whereArgs: [billId, orderId], limit: 1);
        if (bills.isEmpty) throw StateError('Receipt bill does not belong to this order.');
      }
      final now = _now();
      final key = idempotencyKey.trim();
      final receiptId = _id();
      await txn.insert('receipt_prints', {
        'id': receiptId, 'order_id': orderId, 'bill_id': billId, 'format': format,
        'idempotency_key': key, 'printed_by_user_id': actor.user.id,
        'created_at_utc_ms': now,
      }, conflictAlgorithm: ConflictAlgorithm.ignore);
      final saved = await txn.query('receipt_prints',
        where: 'idempotency_key = ?', whereArgs: [key], limit: 1);
      if (saved.isEmpty || saved.single['order_id'] != orderId ||
          saved.single['bill_id'] != billId || saved.single['format'] != format) {
        throw StateError('Receipt idempotency key was reused for a different receipt.');
      }
      await txn.insert('sync_queue', {
        'id': _id(),
        'entity_type': 'receipt_print',
        'entity_id': saved.single['id'],
        'operation': 'upsert',
        'payload_json': jsonEncode({
          'id': saved.single['id'],
          'order_id': orderId,
          'bill_id': billId,
          'format': format,
          'idempotency_key': key,
          'printed_by_user_id': actor.user.id,
          'created_at_utc_ms': saved.single['created_at_utc_ms'],
        }),
        'idempotency_key': 'receipt-print:' + key,
        'status': 'pending',
        'attempt_count': 0,
        'created_at_utc_ms': now,
        'updated_at_utc_ms': now,
      }, conflictAlgorithm: ConflictAlgorithm.ignore);
    });
  }

  Future<List<Map<String, Object?>>> getReceiptPrintHistory(
    String orderId, {required AuthSession actor}
  ) async {
    await _requireReadPermission(actor);
    final db = await database.database;
    return db.query('receipt_prints', where: 'order_id = ?',
      whereArgs: [orderId], orderBy: 'created_at_utc_ms DESC');
  }

}
