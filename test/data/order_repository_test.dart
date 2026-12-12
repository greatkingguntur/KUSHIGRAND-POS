import 'dart:convert';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:kushigrand_pos/data/app_database.dart';
import 'package:kushigrand_pos/data/auth_repository.dart';
import 'package:kushigrand_pos/data/menu_repository.dart';
import 'package:kushigrand_pos/data/order_repository.dart';
import 'package:kushigrand_pos/data/restaurant_profile_repository.dart';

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

  test('server cannot update kitchen preparation status', () async {
    final database = AppDatabase(databasePath: inMemoryDatabasePath);
    await database.database;
    final repository = OrderRepository(database);
    final server = AuthSession(const AuthenticatedUser(
      id: 'server-1',
      displayName: 'Server One',
      role: 'server',
      permissions: {PosPermission.takeOrders, PosPermission.sendKitchenOrders},
    ));
    await expectLater(
      repository.updateKitchenItemStatus(
        actor: server,
        kotItemId: 'missing-kot-item',
        status: 'preparing',
      ),
      throwsA(isA<AuthException>()),
    );
    await database.close();
  });

  test('server cannot cancel or modify kitchen items or complete orders', () async {
    final database = AppDatabase(databasePath: inMemoryDatabasePath);
    await database.database;
    final repository = OrderRepository(database);
    final server = AuthSession(const AuthenticatedUser(
      id: 'server-2',
      displayName: 'Server Two',
      role: 'server',
      permissions: {PosPermission.takeOrders, PosPermission.sendKitchenOrders},
    ));

    await expectLater(
      repository.cancelKitchenItem(
        actor: server,
        kotItemId: 'missing-kot-item',
        reason: 'Customer changed the order',
      ),
      throwsA(isA<AuthException>()),
    );
    await expectLater(
      repository.modifyKitchenItem(
        actor: server,
        kotItemId: 'missing-kot-item',
        quantityMilli: 2000,
        reason: 'Correct quantity',
      ),
      throwsA(isA<AuthException>()),
    );
    await expectLater(
      repository.completeOrder(actor: server, orderId: 'missing-order'),
      throwsA(isA<AuthException>()),
    );
    await database.close();
  });

  test('kitchen-only staff cannot cancel customer orders', () async {
    final database = AppDatabase(databasePath: inMemoryDatabasePath);
    await database.database;
    final repository = OrderRepository(database);
    final kitchen = AuthSession(const AuthenticatedUser(
      id: 'kitchen-1',
      displayName: 'Kitchen One',
      role: 'kitchen',
      permissions: {PosPermission.viewOrders, PosPermission.sendKitchenOrders, PosPermission.updateKitchenStatus},
    ));

    await expectLater(
      repository.cancelOrder(actor: kitchen, orderId: 'missing-order'),
      throwsA(isA<AuthException>()),
    );
    await database.close();
  });


  setUp(() async {
    database = AppDatabase(databasePath: inMemoryDatabasePath);
    await database.database;
    auth = AuthRepository(database);
    await auth.bootstrapOwner(displayName: 'Owner', pin: '1234');
    owner = await auth.signIn(displayName: 'Owner', pin: '1234');
    menu = MenuRepository(database);
    orders = OrderRepository(database);
    await RestaurantProfileRepository(database).saveProfile(
      actor: owner,
      restaurantName: 'KushiGrand',
      businessType: 'full_service',
      taxMode: 'exclusive',
      gstin: '29ABCDE1234F1Z5',
      gstTreatment: 'restaurant_5',
      gstSupplyType: 'intra_state',
      enabledOrderTypes: {'dine_in', 'pickup', 'delivery'},
      enabledModules: {'billing', 'menu', 'orders'},
    );
    teaId = await menu.saveMenuItem(actor: owner, name: 'Tea', pricePaise: 10000,
      taxRateBasisPoints: 500, isVegetarian: true);
  });

  tearDown(() async => database.close());



  test('keeps kiosk retry keys isolated from ordinary POS checkout attempts', () async {
    await orders.saveCheckoutAttempt({'idempotency_key': 'regular-pos-checkout'});
    await orders.saveKioskCheckoutAttempt({'idempotency_key': 'kiosk-checkout'});
    expect((await orders.getCheckoutAttempt())?['idempotency_key'], 'regular-pos-checkout');
    expect((await orders.getKioskCheckoutAttempt())?['idempotency_key'], 'kiosk-checkout');
    await orders.completeKioskCheckoutAttempt();
    expect(await orders.getKioskCheckoutAttempt(), isNull);
    expect((await orders.getCheckoutAttempt())?['idempotency_key'], 'regular-pos-checkout');
  });

  test('allocates sequential outlet-specific kiosk tokens once and keeps payment unpaid', () async {
    final first = await orders.createOrder(
      actor: owner, idempotencyKey: 'kiosk-token-first',
      orderType: 'takeaway', kioskOrder: true,
      lines: [OrderLineInput(menuItemId: teaId, quantityMilli: 1000)],
    );
    final firstToken = await orders.assignKioskToken(
      actor: owner, orderId: first.id, outletId: 'outlet-a', paymentPreference: 'pay_at_counter',
    );
    expect(firstToken, 1);
    expect(first.orderNumber, isNotEmpty);
    expect(await orders.assignKioskToken(
      actor: owner, orderId: first.id, outletId: 'outlet-a', paymentPreference: 'pay_at_counter',
    ), 1);
    final firstStatus = await orders.getKioskOrderStatus(actor: owner, orderId: first.id);
    expect(firstStatus?['kiosk_token'], 1);
    expect(firstStatus?['payment_status'], 'unpaid');

    final second = await orders.createOrder(
      actor: owner, idempotencyKey: 'kiosk-token-second',
      orderType: 'takeaway', kioskOrder: true,
      lines: [OrderLineInput(menuItemId: teaId, quantityMilli: 1000)],
    );
    expect(first.orderNumber, isNot(second.orderNumber));
    expect(await orders.assignKioskToken(
      actor: owner, orderId: second.id, outletId: 'outlet-a', paymentPreference: 'cash_at_counter',
    ), 2);

    final otherOutlet = await orders.createOrder(
      actor: owner, idempotencyKey: 'kiosk-token-other-outlet',
      orderType: 'takeaway', kioskOrder: true,
      lines: [OrderLineInput(menuItemId: teaId, quantityMilli: 1000)],
    );
    expect(await orders.assignKioskToken(
      actor: owner, orderId: otherOutlet.id, outletId: 'outlet-b', paymentPreference: 'pay_at_counter',
    ), 1);
    expect(await orders.getOrderPayments(first.id, actor: owner), isEmpty);
  });


  test('syncs kiosk customer status from KOT progress and records operations metrics', () async {
    final created = await orders.createOrder(
      actor: owner, idempotencyKey: 'kiosk-pr3-status',
      orderType: 'takeaway', kioskOrder: true,
      lines: [OrderLineInput(menuItemId: teaId, quantityMilli: 1000)],
    );
    await orders.assignKioskToken(
      actor: owner, orderId: created.id, outletId: 'outlet-pr3',
      paymentPreference: 'pay_at_counter', authoritativeToken: 17,
      businessDayOverride: '2026-12-13',
    );

    expect((await orders.getKioskOrderStatus(actor: owner, orderId: created.id))?['status'], 'accepted');
    final tickets = await orders.getKitchenTickets(actor: owner, kioskOnly: true);
    expect(tickets, hasLength(1));
    expect(tickets.single['source_channel'], 'kiosk');
    expect(tickets.single['kiosk_token'], 17);

    final items = await orders.getKitchenTicketItems(
      actor: owner, ticketId: tickets.single['id'] as String,
    );
    expect(items, hasLength(1));
    final itemId = items.single['id'] as String;
    await orders.updateKitchenItemStatus(actor: owner, kotItemId: itemId, status: 'preparing');
    expect((await orders.getKioskOrderStatus(actor: owner, orderId: created.id))?['status'], 'preparing');
    await orders.updateKitchenItemStatus(actor: owner, kotItemId: itemId, status: 'ready');
    expect((await orders.getKioskOrderStatus(actor: owner, orderId: created.id))?['status'], 'ready');
    await orders.recordPayment(
      actor: owner,
      orderId: created.id,
      idempotencyKey: 'kiosk-pr3-counter-payment',
      method: 'cash',
      amountPaise: created.totalPaise,
    );
    await orders.updateKitchenItemStatus(actor: owner, kotItemId: itemId, status: 'served');
    expect((await orders.getKioskOrderStatus(actor: owner, orderId: created.id))?['status'], 'ready');
    await orders.completeOrder(actor: owner, orderId: created.id);
    expect((await orders.getKioskOrderStatus(actor: owner, orderId: created.id))?['status'], 'completed');
    expect((await orders.getOrders(actor: owner)).single['status'], 'completed');

    await orders.recordKioskOperationalEvent(
      actor: owner, eventType: 'checkout_failed', details: {'reason': 'test'},
    );
    await orders.recordKioskOperationalEvent(
      actor: owner, eventType: 'session_abandoned',
    );
    final summary = await orders.getKioskOperationsSummary(actor: owner);
    expect(summary['order_count'], 1);
    expect(summary['failed_checkouts'], 1);
    expect(summary['abandoned_sessions'], 1);
  });

  test('stores a cloud-issued token without allocating a conflicting local sequence', () async {
    final created = await orders.createOrder(
      actor: owner, idempotencyKey: 'kiosk-cloud-token-order',
      orderType: 'takeaway',
      lines: [OrderLineInput(menuItemId: teaId, quantityMilli: 1000)],
    );
    expect(await orders.assignKioskToken(
      actor: owner, orderId: created.id, outletId: 'outlet-cloud',
      paymentPreference: 'pay_at_counter', authoritativeToken: 42,
      businessDayOverride: '2026-12-13',
    ), 42);
    final status = await orders.getKioskOrderStatus(actor: owner, orderId: created.id);
    expect(status?['kiosk_token'], 42);
    final next = await orders.createOrder(
      actor: owner, idempotencyKey: 'kiosk-cloud-token-next',
      orderType: 'takeaway',
      lines: [OrderLineInput(menuItemId: teaId, quantityMilli: 1000)],
    );
    expect(await orders.assignKioskToken(
      actor: owner, orderId: next.id, outletId: 'outlet-cloud',
      paymentPreference: 'cash_at_counter', businessDayOverride: '2026-12-13',
    ), 43);
  });

  test('stores Razorpay partial refunds idempotently and prevents over-refunding locally', () async {
    final created = await orders.createOrder(
      actor: owner, idempotencyKey: 'razorpay-refund-order',
      orderType: 'takeaway',
      lines: [OrderLineInput(menuItemId: teaId, quantityMilli: 1000)],
    );
    await orders.recordPayment(
      actor: owner, orderId: created.id, idempotencyKey: 'razorpay-payment-1',
      method: 'other', paymentProvider: 'razorpay',
      providerIntentId: 'intent-server-1', amountPaise: created.totalPaise,
      referenceNumber: 'pay-provider-1',
    );
    final payment = (await orders.getOrderPayments(created.id, actor: owner)).single;
    await orders.recordRazorpayRefund(
      actor: owner, paymentId: payment['id'] as String,
      amountPaise: 5000, reason: 'Customer requested partial refund',
      idempotencyKey: 'refund-key-000001', status: 'pending',
    );
    await orders.recordRazorpayRefund(
      actor: owner, paymentId: payment['id'] as String,
      amountPaise: 5000, reason: 'Customer requested partial refund',
      idempotencyKey: 'refund-key-000001', status: 'processed',
      providerRefundId: 'rfnd-provider-1',
    );
    expect(await orders.getPaymentRefundRecords(created.id, actor: owner), hasLength(1));
    expect((await orders.getOrderPayments(created.id, actor: owner)).single['status'], 'captured');
    await orders.recordRazorpayRefund(
      actor: owner, paymentId: payment['id'] as String,
      amountPaise: 5000, reason: 'Customer requested partial refund',
      idempotencyKey: 'refund-key-000001', status: 'pending',
    );
    expect((await orders.getPaymentRefundRecords(created.id, actor: owner)).single['status'], 'processed');
    await expectLater(
      orders.recordRazorpayRefund(
        actor: owner, paymentId: payment['id'] as String,
        amountPaise: created.totalPaise, reason: 'Over refund attempt',
        idempotencyKey: 'refund-key-000002', status: 'pending',
      ),
      throwsA(isA<StateError>()),
    );
  });

  test('server cannot read payment or refund financial records', () async {
    final created = await orders.createOrder(
      actor: owner,
      idempotencyKey: 'restricted-payment-read-order',
      orderType: 'takeaway',
      lines: [OrderLineInput(menuItemId: teaId, quantityMilli: 1000)],
    );
    await orders.recordPayment(
      actor: owner,
      orderId: created.id,
      idempotencyKey: 'restricted-payment-read-payment',
      method: 'cash',
      amountPaise: created.totalPaise,
    );
    await auth.createStaff(
      actor: owner,
      displayName: 'Restricted Server',
      pin: '6789',
      role: 'server',
    );
    final server = await auth.signIn(displayName: 'Restricted Server', pin: '6789');
    await expectLater(
      orders.getOrderPayments(created.id, actor: server),
      throwsA(isA<AuthException>()),
    );
    await expectLater(
      orders.getPaymentRefundRecords(created.id, actor: server),
      throwsA(isA<AuthException>()),
    );
    await expectLater(
      orders.getOrderRefunds(created.id, actor: server),
      throwsA(isA<AuthException>()),
    );
  });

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
      orderType: 'takeaway', customerName: 'Test Guest', customerPhone: '9876543210',
      notes: 'Less sugar', lines: [OrderLineInput(menuItemId: teaId, quantityMilli: 2000)]);
    expect(created.reused, isFalse);
    expect(created.totalPaise, 21000);
    final db = await database.database;
    final orderRows = await db.query('orders');
    expect(orderRows.length, 1);
    expect(orderRows.single['subtotal_paise'], 20000);
    expect(orderRows.single['tax_paise'], 1000);
    expect(orderRows.single['status'], 'placed');
    final snapshots = await orders.getOrderItems(created.id, actor: owner);
    expect(snapshots.single['item_name_snapshot'], 'Tea');
    expect(snapshots.single['unit_price_paise'], 10000);
    final kotTickets = await db.query('kot_tickets');
    final kotItems = await db.query('kot_items');
    expect(kotTickets, hasLength(1));
    expect(kotItems, hasLength(1));
    final orderEvents = await db.query(
      'sync_queue',
      where: 'entity_type = ?',
      whereArgs: ['order'],
    );
    expect(orderEvents, hasLength(1));
    final payload = jsonDecode(orderEvents.single['payload_json'] as String)
        as Map<String, dynamic>;
    expect(payload['customer_name'], 'Test Guest');
    expect(payload['customer_phone'], '9876543210');
    expect(payload['notes'], 'Less sugar');
    final ticketSnapshots = payload['kot_tickets'] as List<dynamic>;
    expect(ticketSnapshots, hasLength(1));
    final ticket = ticketSnapshots.single as Map<String, dynamic>;
    expect(ticket['id'], kotTickets.single['id']);
    expect(ticket['station_name'], 'Main Kitchen');
    final ticketItemSnapshots = ticket['items'] as List<dynamic>;
    expect(ticketItemSnapshots, hasLength(1));
    expect(ticketItemSnapshots.single['id'], kotItems.single['id']);
    expect(ticketItemSnapshots.single['order_item_id'], snapshots.single['id']);
  });

  test('order reads require active viewOrders access and hide financial amounts', () async {
    final created = await orders.createOrder(
      actor: owner,
      idempotencyKey: 'order-read-permissions',
      orderType: 'takeaway',
      lines: [OrderLineInput(menuItemId: teaId, quantityMilli: 1000)],
    );

    final noOrderAccess = AuthSession(AuthenticatedUser(
      id: owner.user.id,
      displayName: 'Restricted',
      role: 'server',
      permissions: const {},
    ));
    await expectLater(
      orders.getOrders(actor: noOrderAccess),
      throwsA(isA<AuthException>()),
    );
    await expectLater(
      orders.getOrderItems(created.id, actor: noOrderAccess),
      throwsA(isA<AuthException>()),
    );

    final orderViewer = AuthSession(AuthenticatedUser(
      id: owner.user.id,
      displayName: 'Server',
      role: 'server',
      permissions: const {PosPermission.viewOrders},
    ));
    final visibleOrders = await orders.getOrders(actor: orderViewer);
    expect(visibleOrders, hasLength(1));
    for (final field in [
      'subtotal_paise', 'discount_paise', 'tax_paise', 'cgst_paise',
      'sgst_paise', 'igst_paise', 'service_charge_paise',
      'total_paise', 'paid_paise',
    ]) {
      expect(visibleOrders.single.containsKey(field), isFalse, reason: field);
    }
    final visibleItems = await orders.getOrderItems(created.id, actor: orderViewer);
    expect(visibleItems, hasLength(1));
    for (final field in [
      'unit_price_paise', 'discount_paise', 'tax_rate_basis_points',
      'line_total_paise',
    ]) {
      expect(visibleItems.single.containsKey(field), isFalse, reason: field);
    }
  });

  test('central GST overrides menu tax and persists CGST and SGST split', () async {
    await menu.saveMenuItem(actor: owner, id: teaId, name: 'Tea', pricePaise: 10000,
      taxRateBasisPoints: 1800, isVegetarian: true);
    final created = await orders.createOrder(actor: owner, idempotencyKey: 'central-gst-5',
      orderType: 'takeaway', lines: [OrderLineInput(menuItemId: teaId, quantityMilli: 1000)]);
    final row = (await (await database.database).query('orders',
      where: 'id = ?', whereArgs: [created.id])).single;
    expect(row['gst_rate_basis_points'], 500);
    expect(row['tax_paise'], 500);
    expect(row['cgst_paise'], 250);
    expect(row['sgst_paise'], 250);
    expect(row['igst_paise'], 0);
    expect(created.totalPaise, 10500);
  });

  test('inter-state central GST is persisted as IGST only', () async {
    await RestaurantProfileRepository(database).saveProfile(
      actor: owner,
      restaurantName: 'KushiGrand', businessType: 'full_service',
      taxMode: 'exclusive', gstin: '29ABCDE1234F1Z5',
      gstTreatment: 'restaurant_5', gstSupplyType: 'inter_state',
      enabledOrderTypes: {'dine_in', 'pickup', 'delivery'},
      enabledModules: {'billing', 'menu', 'orders'},
    );
    final created = await orders.createOrder(actor: owner, idempotencyKey: 'central-gst-igst',
      orderType: 'takeaway', lines: [OrderLineInput(menuItemId: teaId, quantityMilli: 1000)]);
    final row = (await (await database.database).query('orders',
      where: 'id = ?', whereArgs: [created.id])).single;
    expect(row['cgst_paise'], 0);
    expect(row['sgst_paise'], 0);
    expect(row['igst_paise'], 500);
  });

  test('order creation is idempotent and preserves original item snapshot', () async {
    final first = await orders.createOrder(actor: owner, idempotencyKey: 'retry-order',
      orderType: 'takeaway', lines: [OrderLineInput(menuItemId: teaId, quantityMilli: 1000)]);
    await menu.saveMenuItem(actor: owner, id: teaId, name: 'Tea', pricePaise: 15000,
      taxRateBasisPoints: 1200, isVegetarian: true);
    final retry = await orders.createOrder(actor: owner, idempotencyKey: 'retry-order',
      orderType: 'takeaway', lines: [OrderLineInput(menuItemId: teaId, quantityMilli: 1000)]);
    expect(retry.id, first.id);
    expect(retry.reused, isTrue);
    expect(retry.totalPaise, 10500);
    expect((await orders.getOrderItems(first.id, actor: owner)).single['unit_price_paise'], 10000);
    expect(await (await database.database).query('orders'), hasLength(1));
  });

  test('rejects reuse of order idempotency key with a different request', () async {
    final first = await orders.createOrder(
      actor: owner,
      idempotencyKey: 'same-order-key',
      orderType: 'takeaway',
      lines: [OrderLineInput(menuItemId: teaId, quantityMilli: 1000)],
    );

    final identicalRetry = await orders.createOrder(
      actor: owner,
      idempotencyKey: 'same-order-key',
      orderType: 'takeaway',
      lines: [OrderLineInput(menuItemId: teaId, quantityMilli: 1000)],
    );
    expect(identicalRetry.id, first.id);
    expect(identicalRetry.reused, isTrue);
    await expectLater(
      orders.createOrder(
        actor: owner,
        idempotencyKey: 'same-order-key',
        orderType: 'takeaway',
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
    var row = (await orders.getOrders(actor: owner)).single;
    expect(row['payment_status'], 'partial');
    await expectLater(orders.recordPayment(actor: owner, orderId: order.id,
      idempotencyKey: 'too-much', method: 'upi', amountPaise: 6000),
      throwsA(isA<ArgumentError>()));
    await orders.recordPayment(actor: owner, orderId: order.id,
      idempotencyKey: 'cash-2', method: 'cash', amountPaise: 5500);
    row = (await orders.getOrders(actor: owner)).single;
    expect(row['payment_status'], 'paid');
    final db = await database.database;
    expect((await db.query('payments')).length, 2);
    expect((await db.query('sync_queue', where: 'entity_type = ?', whereArgs: ['payment'])).length, 2);
  });

  test('Razorpay payment provider is stored explicitly and retries remain idempotent', () async {
    final order = await orders.createOrder(actor: owner, idempotencyKey: 'razorpay-order',
      orderType: 'takeaway', lines: [OrderLineInput(menuItemId: teaId, quantityMilli: 1000)]);
    final paymentId = await orders.recordPayment(
      actor: owner,
      orderId: order.id,
      idempotencyKey: 'razorpay-payment-key',
      method: 'other',
      paymentProvider: 'razorpay',
      amountPaise: order.totalPaise,
      referenceNumber: 'pay_test_123',
    );
    final retryId = await orders.recordPayment(
      actor: owner,
      orderId: order.id,
      idempotencyKey: 'razorpay-payment-key',
      method: 'other',
      paymentProvider: 'razorpay',
      amountPaise: order.totalPaise,
      referenceNumber: 'pay_test_123',
    );
    expect(retryId, paymentId);
    final row = (await (await database.database).query('payments',
      where: 'id = ?', whereArgs: [paymentId])).single;
    expect(row['payment_method'], 'other');
    expect(row['payment_provider'], 'razorpay');
    final event = (await (await database.database).query('sync_queue',
      where: 'entity_type = ? AND entity_id = ?', whereArgs: ['payment', paymentId])).single;
    expect(event['payload_json'], contains('"provider":"razorpay"'));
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
    expect((await orders.getOrders(actor: owner)).single['status'], 'completed');
    expect((await db.query('sync_queue', where: 'idempotency_key = ?',
      whereArgs: ['order:${order.id}:completed'])), hasLength(1));
    expect((await db.query('audit_logs', where: 'action = ?', whereArgs: ['order_completed'])), hasLength(1));
  });

  test('cancelling an unpaid order cancels its KOT and records sync and audit', () async {
    final order = await orders.createOrder(actor: owner, idempotencyKey: 'cancel-order',
      orderType: 'takeaway', lines: [OrderLineInput(menuItemId: teaId, quantityMilli: 1000)]);
    await orders.cancelOrder(actor: owner, orderId: order.id);
    expect((await orders.getOrders(actor: owner)).single['status'], 'cancelled');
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
    expect((await orders.getOrders(actor: owner)).single['status'], 'placed');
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
    final row = (await orders.getOrders(actor: owner)).single;
    expect(row['payment_status'], 'refunded');
    expect(row['paid_paise'], 0);
    expect(await orders.getOrderRefunds(order.id, actor: owner), hasLength(2));
    expect((await orders.getOrderPayments(order.id, actor: owner)).every((p) => p['status'] == 'refunded'), isTrue);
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
    expect((await orders.getOrders(actor: owner)).single['payment_status'], 'partial');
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
    expect(await orders.getOrders(actor: owner), isEmpty);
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
    expect(await orders.getOrderPayments(order.id, actor: owner), hasLength(1));
  });
  test('applies fixed discount before GST and adds service charge to order total', () async {
    final order = await orders.createOrder(
      actor: owner,
      idempotencyKey: 'adjusted-checkout',
      orderType: 'takeaway',
      lines: [OrderLineInput(menuItemId: teaId, quantityMilli: 1000)],
      discountPaise: 1000,
      serviceChargePaise: 500,
    );
    expect(order.totalPaise, 9950);
    final row = (await orders.getOrders(actor: owner)).single;
    expect(row['subtotal_paise'], 10000);
    expect(row['discount_paise'], 1000);
    expect(row['tax_paise'], 450);
    expect(row['service_charge_paise'], 500);
    expect(row['total_paise'], 9950);
  });

  test('rejects discounts greater than subtotal and negative service charges', () async {
    await expectLater(
      orders.createOrder(actor: owner, idempotencyKey: 'bad-discount',
        orderType: 'takeaway',
        lines: [OrderLineInput(menuItemId: teaId, quantityMilli: 1000)],
        discountPaise: 10001),
      throwsA(isA<ArgumentError>()),
    );
    await expectLater(
      orders.createOrder(actor: owner, idempotencyKey: 'bad-service',
        orderType: 'takeaway',
        lines: [OrderLineInput(menuItemId: teaId, quantityMilli: 1000)],
        serviceChargePaise: -1),
      throwsA(isA<ArgumentError>()),
    );
  });


  test('inclusive GST discount and paise rounding match the persisted bill total', () async {
    await RestaurantProfileRepository(database).saveProfile(
      actor: owner,
      restaurantName: 'KushiGrand', businessType: 'full_service',
      taxMode: 'inclusive', gstin: '29ABCDE1234F1Z5',
      gstTreatment: 'restaurant_5', gstSupplyType: 'intra_state',
      enabledOrderTypes: {'dine_in', 'pickup', 'delivery'},
      enabledModules: {'billing', 'menu', 'orders'},
    );
    final created = await orders.createOrder(
      actor: owner, idempotencyKey: 'inclusive-discount-rounding',
      orderType: 'takeaway',
      lines: [OrderLineInput(menuItemId: teaId, quantityMilli: 1000)],
      discountPaise: 1000,
    );
    final row = (await orders.getOrders(actor: owner)).single;
    expect(row['subtotal_paise'], 10000);
    expect(row['discount_paise'], 1000);
    expect(row['tax_paise'], 429);
    expect(row['cgst_paise'], 214);
    expect(row['sgst_paise'], 215);
    expect(row['igst_paise'], 0);
    expect(row['total_paise'], 9000);
    expect(created.totalPaise, 9000);
  });

  test('payment validation failure can be retried without duplicate order or payment', () async {
    final attempt = <String, Object?>{
      'order_key': 'retry-after-payment-failure-order',
      'payment_key': 'retry-after-payment-failure-payment',
      'order_type': 'takeaway',
      'table_id': null,
      'lines': [{'menu_item_id': teaId, 'quantity_milli': 1000}],
    };
    await orders.saveCheckoutAttempt(attempt);
    final created = await orders.createOrder(
      actor: owner,
      idempotencyKey: attempt['order_key']! as String,
      orderType: 'takeaway',
      lines: [OrderLineInput(menuItemId: teaId, quantityMilli: 1000)],
    );
    await expectLater(
      orders.recordPayment(
        actor: owner, orderId: created.id,
        idempotencyKey: attempt['payment_key']! as String,
        method: 'unsupported', amountPaise: created.totalPaise,
      ),
      throwsA(isA<ArgumentError>()),
    );
    expect(await orders.getCheckoutAttempt(), attempt);
    expect(await (await database.database).query('orders'), hasLength(1));
    expect(await orders.getOrderPayments(created.id, actor: owner), isEmpty);

    final paymentId = await orders.recordPayment(
      actor: owner, orderId: created.id,
      idempotencyKey: attempt['payment_key']! as String,
      method: 'cash', amountPaise: created.totalPaise,
    );
    final retryPaymentId = await orders.recordPayment(
      actor: owner, orderId: created.id,
      idempotencyKey: attempt['payment_key']! as String,
      method: 'cash', amountPaise: created.totalPaise,
    );
    expect(retryPaymentId, paymentId);
    expect(await orders.getOrderPayments(created.id, actor: owner), hasLength(1));
    expect((await orders.getOrders(actor: owner)).single['payment_status'], 'paid');
    expect(await (await database.database).query('kot_tickets'), hasLength(1));
    expect(await (await database.database).query('payments'), hasLength(1));
    await orders.completeCheckoutAttempt();
    expect(await orders.getCheckoutAttempt(), isNull);
  });

}
