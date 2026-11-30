import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:kushigrand_pos/data/app_database.dart';
import 'package:kushigrand_pos/data/auth_repository.dart';
import 'package:kushigrand_pos/data/menu_repository.dart';
import 'package:kushigrand_pos/data/order_repository.dart';

void main() {
  late AppDatabase database;
  late AuthRepository auth;
  late AuthSession owner;
  late MenuRepository menu;
  late OrderRepository orders;
  late String teaId;

  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  setUp(() async {
    database = AppDatabase(databasePath: inMemoryDatabasePath);
    await database.database;
    auth = AuthRepository(database);
    await auth.bootstrapOwner(displayName: 'Owner', pin: '1234');
    owner = await auth.signIn(displayName: 'Owner', pin: '1234');
    menu = MenuRepository(database);
    orders = OrderRepository(database);
    teaId = await menu.saveMenuItem(actor: owner, name: 'Tea', pricePaise: 10000,
      taxRateBasisPoints: 500, isVegetarian: true);
  });

  tearDown(() async => database.close());

  test('checkout attempt survives repository recreation and retains idempotency keys', () async {
    final attempt = <String, Object?>{
      'order_key': 'durable-order-key',
      'payment_key': 'durable-payment-key',
      'order_type': 'takeaway',
      'table_id': null,
      'method': 'cash',
      'lines': [
        {'menu_item_id': teaId, 'quantity_milli': 1000},
      ],
    };
    await orders.saveCheckoutAttempt(attempt);
    final reopenedRepository = OrderRepository(database);
    expect(await reopenedRepository.getCheckoutAttempt(), attempt);

    final order = await reopenedRepository.createOrder(
      actor: owner,
      idempotencyKey: attempt['order_key']! as String,
      orderType: attempt['order_type']! as String,
      lines: [OrderLineInput(menuItemId: teaId, quantityMilli: 1000)],
    );
    final retry = await reopenedRepository.createOrder(
      actor: owner,
      idempotencyKey: attempt['order_key']! as String,
      orderType: attempt['order_type']! as String,
      lines: [OrderLineInput(menuItemId: teaId, quantityMilli: 1000)],
    );
    expect(retry.id, order.id);
    expect(retry.reused, isTrue);

    await reopenedRepository.recordPayment(
      actor: owner,
      orderId: order.id,
      idempotencyKey: attempt['payment_key']! as String,
      method: attempt['method']! as String,
      amountPaise: order.totalPaise,
    );
    await reopenedRepository.recordPayment(
      actor: owner,
      orderId: order.id,
      idempotencyKey: attempt['payment_key']! as String,
      method: attempt['method']! as String,
      amountPaise: order.totalPaise,
    );
    expect(await (await database.database).query('orders'), hasLength(1));
    expect(await (await database.database).query('payments'), hasLength(1));

    await reopenedRepository.completeCheckoutAttempt();
    expect(await reopenedRepository.getCheckoutAttempt(), isNull);
  });

  test('creates order, snapshots item pricing, and queues one KOT and sync event', () async {
    final created = await orders.createOrder(actor: owner, idempotencyKey: 'checkout-1',
      orderType: 'takeaway', lines: [OrderLineInput(menuItemId: teaId, quantityMilli: 2000)]);
    expect(created.reused, isFalse);
    expect(created.totalPaise, 21000);
    final db = await database.database;
    final orderRows = await db.query('orders');
    expect(orderRows.length, 1);
    expect(orderRows.single['subtotal_paise'], 20000);
    expect(orderRows.single['tax_paise'], 1000);
    expect(orderRows.single['status'], 'placed');
    final snapshots = await orders.getOrderItems(created.id);
    expect(snapshots.single['item_name_snapshot'], 'Tea');
    expect(snapshots.single['unit_price_paise'], 10000);
    expect((await db.query('kot_tickets')).length, 1);
    expect((await db.query('kot_items')).length, 1);
    expect((await db.query('sync_queue', where: 'entity_type = ?', whereArgs: ['order'])).length, 1);
  });

  test('order creation is idempotent and preserves original item snapshot', () async {
    final first = await orders.createOrder(actor: owner, idempotencyKey: 'retry-order',
      orderType: 'dine_in', lines: [OrderLineInput(menuItemId: teaId, quantityMilli: 1000)]);
    await menu.saveMenuItem(actor: owner, id: teaId, name: 'Tea', pricePaise: 15000,
      taxRateBasisPoints: 1200, isVegetarian: true);
    final retry = await orders.createOrder(actor: owner, idempotencyKey: 'retry-order',
      orderType: 'dine_in', lines: [OrderLineInput(menuItemId: teaId, quantityMilli: 1000)]);
    expect(retry.id, first.id);
    expect(retry.reused, isTrue);
    expect(retry.totalPaise, 10500);
    expect((await orders.getOrderItems(first.id)).single['unit_price_paise'], 10000);
    expect(await (await database.database).query('orders'), hasLength(1));
  });

  test('rejects reuse of order idempotency key with a different request', () async {
    final first = await orders.createOrder(
      actor: owner,
      idempotencyKey: 'same-order-key',
      orderType: 'dine_in',
      lines: [OrderLineInput(menuItemId: teaId, quantityMilli: 1000)],
    );

    await expectLater(
      orders.createOrder(
        actor: owner,
        idempotencyKey: 'same-order-key',
        orderType: 'takeaway',
        lines: [OrderLineInput(menuItemId: teaId, quantityMilli: 1000)],
      ),
      throwsA(isA<StateError>()),
    );
    await expectLater(
      orders.createOrder(
        actor: owner,
        idempotencyKey: 'same-order-key',
        orderType: 'dine_in',
        lines: [OrderLineInput(menuItemId: teaId, quantityMilli: 2000)],
      ),
      throwsA(isA<StateError>()),
    );

    final db = await database.database;
    expect((await db.query('orders')), hasLength(1));
    expect((await db.query('order_items', where: 'order_id = ?', whereArgs: [first.id])), hasLength(1));
    expect((await db.query('kot_tickets', where: 'order_id = ?', whereArgs: [first.id])), hasLength(1));
    expect((await db.query('sync_queue', where: 'entity_type = ?', whereArgs: ['order'])), hasLength(1));
  });

  test('rejects unreviewed or unavailable menu items and invalid quantities', () async {
    final unreviewed = await (await database.database).insert('menu_items', {
      'id': 'needs-review', 'name': 'Unknown item', 'price_paise': 1000,
      'tax_rate_basis_points': 0, 'is_vegetarian': 1, 'is_available': 1,
      'sort_order': 0, 'needs_review': 1,
      'created_at_utc_ms': DateTime.now().millisecondsSinceEpoch,
      'updated_at_utc_ms': DateTime.now().millisecondsSinceEpoch,
    });
    expect(unreviewed, greaterThan(0));
    await expectLater(orders.createOrder(actor: owner, idempotencyKey: 'bad-review',
      orderType: 'takeaway', lines: [const OrderLineInput(menuItemId: 'needs-review', quantityMilli: 1000)]),
      throwsA(isA<StateError>()));
    await expectLater(orders.createOrder(actor: owner, idempotencyKey: 'bad-qty',
      orderType: 'takeaway', lines: [OrderLineInput(menuItemId: teaId, quantityMilli: 0)]),
      throwsA(isA<ArgumentError>()));
    expect(await (await database.database).query('orders'), isEmpty);
  });

  test('payment capture is idempotent, supports partial payment and prevents overpayment', () async {
    final order = await orders.createOrder(actor: owner, idempotencyKey: 'pay-order',
      orderType: 'takeaway', lines: [OrderLineInput(menuItemId: teaId, quantityMilli: 1000)]);
    final first = await orders.recordPayment(actor: owner, orderId: order.id,
      idempotencyKey: 'cash-1', method: 'cash', amountPaise: 5000);
    final retry = await orders.recordPayment(actor: owner, orderId: order.id,
      idempotencyKey: 'cash-1', method: 'cash', amountPaise: 5000);
    expect(retry, first);
    var row = (await orders.getOrders()).single;
    expect(row['payment_status'], 'partial');
    await expectLater(orders.recordPayment(actor: owner, orderId: order.id,
      idempotencyKey: 'too-much', method: 'upi', amountPaise: 6000),
      throwsA(isA<ArgumentError>()));
    await orders.recordPayment(actor: owner, orderId: order.id,
      idempotencyKey: 'cash-2', method: 'cash', amountPaise: 5500);
    row = (await orders.getOrders()).single;
    expect(row['payment_status'], 'paid');
    final db = await database.database;
    expect((await db.query('payments')).length, 2);
    expect((await db.query('sync_queue', where: 'entity_type = ?', whereArgs: ['payment'])).length, 2);
  });

  test('order completion requires full payment and ready kitchen state', () async {
    final order = await orders.createOrder(actor: owner, idempotencyKey: 'complete-order',
      orderType: 'takeaway', lines: [OrderLineInput(menuItemId: teaId, quantityMilli: 1000)]);
    await expectLater(orders.completeOrder(actor: owner, orderId: order.id),
      throwsA(isA<StateError>()));
    final db = await database.database;
    final ticket = (await db.query('kot_tickets')).single;
    await orders.updateKitchenTicketStatus(actor: owner, ticketId: ticket['id'] as String, status: 'preparing');
    await orders.updateKitchenTicketStatus(actor: owner, ticketId: ticket['id'] as String, status: 'ready');
    await orders.recordPayment(actor: owner, orderId: order.id, idempotencyKey: 'complete-payment',
      method: 'cash', amountPaise: order.totalPaise);
    await orders.completeOrder(actor: owner, orderId: order.id);
    expect((await orders.getOrders()).single['status'], 'completed');
    expect((await db.query('sync_queue', where: 'idempotency_key = ?',
      whereArgs: ['order:${order.id}:completed'])), hasLength(1));
    expect((await db.query('audit_logs', where: 'action = ?', whereArgs: ['order_completed'])), hasLength(1));
  });

  test('cancelling an unpaid order cancels its KOT and records sync and audit', () async {
    final order = await orders.createOrder(actor: owner, idempotencyKey: 'cancel-order',
      orderType: 'dine_in', lines: [OrderLineInput(menuItemId: teaId, quantityMilli: 1000)]);
    await orders.cancelOrder(actor: owner, orderId: order.id);
    expect((await orders.getOrders()).single['status'], 'cancelled');
    final db = await database.database;
    expect((await db.query('kot_tickets')).single['status'], 'cancelled');
    expect((await db.query('kot_items')).single['status'], 'cancelled');
    expect((await db.query('sync_queue', where: 'idempotency_key = ?',
      whereArgs: ['order:${order.id}:cancelled'])), hasLength(1));
    expect((await db.query('audit_logs', where: 'action = ?', whereArgs: ['order_cancelled'])), hasLength(1));
  });

  test('prevents cancellation of partially paid orders', () async {
    final order = await orders.createOrder(actor: owner, idempotencyKey: 'partial-cancel-order',
      orderType: 'takeaway', lines: [OrderLineInput(menuItemId: teaId, quantityMilli: 1000)]);
    await orders.recordPayment(actor: owner, orderId: order.id, idempotencyKey: 'partial-cancel-payment',
      method: 'cash', amountPaise: 1000);
    await expectLater(orders.cancelOrder(actor: owner, orderId: order.id),
      throwsA(isA<StateError>()));
    expect((await orders.getOrders()).single['status'], 'placed');
  });


  test('full refund is manager/owner-only, atomic, auditable and idempotent', () async {
    final order = await orders.createOrder(actor: owner, idempotencyKey: 'refund-order',
      orderType: 'takeaway', lines: [OrderLineInput(menuItemId: teaId, quantityMilli: 1000)]);
    await orders.recordPayment(actor: owner, orderId: order.id, idempotencyKey: 'refund-cash-1',
      method: 'cash', amountPaise: 5000);
    await orders.recordPayment(actor: owner, orderId: order.id, idempotencyKey: 'refund-upi-2',
      method: 'upi', amountPaise: order.totalPaise - 5000);
    await auth.createStaff(actor: owner, displayName: 'Manager',
      pin: '5678', role: 'manager');
    final manager = await auth.signIn(displayName: 'Manager', pin: '5678');
    final refunded = await orders.refundOrder(actor: manager, orderId: order.id,
      reason: 'Customer requested cancellation');
    expect(refunded, order.totalPaise);
    expect(await orders.refundOrder(actor: manager, orderId: order.id,
      reason: 'Retry'), order.totalPaise);
    final row = (await orders.getOrders()).single;
    expect(row['payment_status'], 'refunded');
    expect(row['paid_paise'], 0);
    expect(await orders.getOrderRefunds(order.id), hasLength(2));
    expect((await orders.getOrderPayments(order.id)).every((p) => p['status'] == 'refunded'), isTrue);
    final db = await database.database;
    expect(await db.query('audit_logs', where: "action = 'order_refunded'"), hasLength(1));
    expect(await db.query('sync_queue', where: "entity_type = 'refund'"), hasLength(2));
  });

  test('cashier cannot refund and partial payments cannot be refunded', () async {
    final order = await orders.createOrder(actor: owner, idempotencyKey: 'refund-denied-order',
      orderType: 'takeaway', lines: [OrderLineInput(menuItemId: teaId, quantityMilli: 1000)]);
    await orders.recordPayment(actor: owner, orderId: order.id, idempotencyKey: 'refund-partial-payment',
      method: 'cash', amountPaise: 1000);
    await auth.createStaff(actor: owner, displayName: 'Cashier',
      pin: '5678', role: 'cashier');
    final cashier = await auth.signIn(displayName: 'Cashier', pin: '5678');
    await expectLater(orders.refundOrder(actor: cashier, orderId: order.id,
      reason: 'Test'), throwsA(isA<AuthException>()));
    await expectLater(orders.refundOrder(actor: owner, orderId: order.id,
      reason: 'Test'), throwsA(isA<StateError>()));
    expect((await orders.getOrders()).single['payment_status'], 'partial');
  });


  test('tracked stock is deducted on order creation and restored exactly once on cancellation', () async {
    final db = await database.database;
    await db.update('menu_items', {
      'inventory_enabled': 1, 'stock_quantity_milli': 5000,
      'low_stock_threshold_milli': 1000,
    }, where: 'id = ?', whereArgs: [teaId]);
    final order = await orders.createOrder(actor: owner, idempotencyKey: 'tracked-stock-order',
      orderType: 'takeaway', lines: [OrderLineInput(menuItemId: teaId, quantityMilli: 2000)]);
    expect((await db.query('menu_items', where: 'id = ?', whereArgs: [teaId])).single['stock_quantity_milli'], 3000);
    await orders.cancelOrder(actor: owner, orderId: order.id);
    expect((await db.query('menu_items', where: 'id = ?', whereArgs: [teaId])).single['stock_quantity_milli'], 5000);
    await orders.cancelOrder(actor: owner, orderId: order.id);
    expect((await db.query('menu_items', where: 'id = ?', whereArgs: [teaId])).single['stock_quantity_milli'], 5000);
  });

  test('insufficient tracked stock rolls back order creation', () async {
    final db = await database.database;
    await db.update('menu_items', {
      'inventory_enabled': 1, 'stock_quantity_milli': 1000,
      'low_stock_threshold_milli': 0,
    }, where: 'id = ?', whereArgs: [teaId]);
    await expectLater(orders.createOrder(actor: owner, idempotencyKey: 'insufficient-stock-order',
      orderType: 'takeaway', lines: [OrderLineInput(menuItemId: teaId, quantityMilli: 2000)]),
      throwsA(isA<StateError>()));
    expect(await orders.getOrders(), isEmpty);
    expect((await db.query('menu_items', where: 'id = ?', whereArgs: [teaId])).single['stock_quantity_milli'], 1000);
  });

  test('rejects reuse of payment idempotency key with different payload', () async {
    final order = await orders.createOrder(actor: owner, idempotencyKey: 'pay-key-order',
      orderType: 'takeaway', lines: [OrderLineInput(menuItemId: teaId, quantityMilli: 1000)]);
    await orders.recordPayment(actor: owner, orderId: order.id, idempotencyKey: 'same-key',
      method: 'cash', amountPaise: 1000);
    await expectLater(orders.recordPayment(actor: owner, orderId: order.id, idempotencyKey: 'same-key',
      method: 'upi', amountPaise: 1000), throwsA(isA<StateError>()));
    await expectLater(orders.recordPayment(actor: owner, orderId: order.id, idempotencyKey: 'same-key',
      method: 'cash', amountPaise: 1000, referenceNumber: 'UPI-REF-CHANGED'),
      throwsA(isA<StateError>()));
    final sameReferenceRetry = await orders.recordPayment(
      actor: owner,
      orderId: order.id,
      idempotencyKey: 'same-key',
      method: 'cash',
      amountPaise: 1000,
      referenceNumber: '  ',
    );
    expect(sameReferenceRetry, isNotEmpty);
    expect(await orders.getOrderPayments(order.id), hasLength(1));
  });

  test('recipe ingredient stock is restored exactly once when an unpaid order is cancelled and synced', () async {
    final db = await database.database;
    await db.insert('ingredients', {
      'id': 'flour-test',
      'name': 'Flour Test',
      'unit_code': 'g',
      'stock_quantity_milli': 10000,
      'low_stock_threshold_milli': 1000,
      'is_active': 1,
      'created_at_utc_ms': 1000,
      'updated_at_utc_ms': 1000,
    });
    await db.insert('recipe_components', {
      'id': 'tea-flour-recipe',
      'menu_item_id': teaId,
      'ingredient_id': 'flour-test',
      'quantity_per_menu_unit_milli': 1500,
    });

    final order = await orders.createOrder(
      actor: owner,
      idempotencyKey: 'recipe-cancel-order',
      orderType: 'takeaway',
      lines: [OrderLineInput(menuItemId: teaId, quantityMilli: 2000)],
    );

    expect((await db.query('ingredients')).single['stock_quantity_milli'], 7000);
    final sale = await db.query('ingredient_movements',
      where: "reference_id = ? AND movement_type = 'recipe_sale'",
      whereArgs: [order.id]);
    expect(sale, hasLength(1));
    expect(sale.single['quantity_delta_milli'], -3000);

    await orders.cancelOrder(actor: owner, orderId: order.id);
    await orders.cancelOrder(actor: owner, orderId: order.id);

    expect((await db.query('ingredients')).single['stock_quantity_milli'], 10000);
    final voids = await db.query('ingredient_movements',
      where: "reference_id = ? AND movement_type = 'recipe_sale_void'",
      whereArgs: [order.id]);
    expect(voids, hasLength(1));
    expect(voids.single['quantity_delta_milli'], 3000);

    final queuedVoids = await db.query('sync_queue',
      where: "entity_type = 'ingredient_movement' AND entity_id = ?",
      whereArgs: ['recipe-sale-void:${order.id}:flour-test']);
    expect(queuedVoids, hasLength(1));
    expect(queuedVoids.single['status'], 'pending');
  });

}
