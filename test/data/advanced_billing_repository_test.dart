import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:kushigrand_pos/data/advanced_billing_repository.dart';
import 'package:kushigrand_pos/data/app_database.dart';
import 'package:kushigrand_pos/data/restaurant_profile_repository.dart';
import 'package:kushigrand_pos/data/auth_repository.dart';
import 'package:kushigrand_pos/data/menu_repository.dart';
import 'package:kushigrand_pos/data/order_repository.dart';

void main() {
  late AppDatabase database;
  late AuthRepository auth;
  late AuthSession owner;
  late OrderRepository orders;
  late AdvancedBillingRepository billing;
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
    await RestaurantProfileRepository(database).saveProfile(
      actor: owner,
      restaurantName: 'KushiGrand',
      businessType: 'full_service',
      taxMode: 'exclusive',
      gstin: '29ABCDE1234F1Z5',
      gstTreatment: 'restaurant_5',
      gstSupplyType: 'intra_state',
      enabledOrderTypes: RestaurantProfileRepository.orderTypes.keys.toSet(),
      enabledModules: RestaurantProfileRepository.modules.keys.toSet(),
    );
    final menu = MenuRepository(database);
    teaId = await menu.saveMenuItem(actor: owner, name: 'Tea',
      pricePaise: 10000, taxRateBasisPoints: 500, isVegetarian: true);
    orders = OrderRepository(database);
    billing = AdvancedBillingRepository(database);
  });

  tearDown(() async => database.close());

  test('splits all order quantities exactly and accepts mixed bill payments idempotently', () async {
    final order = await orders.createOrder(actor: owner, idempotencyKey: 'split-order',
      orderType: 'takeaway', lines: [OrderLineInput(menuItemId: teaId, quantityMilli: 2000)]);
    final item = (await orders.getOrderItems(order.id, actor: owner)).single;
    final bills = await billing.createSplitBills(actor: owner, orderId: order.id,
      idempotencyKey: 'split-request-1', bills: [
        [SplitBillLineInput(orderItemId: item['id'] as String, quantityMilli: 1000)],
        [SplitBillLineInput(orderItemId: item['id'] as String, quantityMilli: 1000)],
      ]);
    expect(bills, hasLength(2));
    expect(bills.fold<int>(0, (sum, b) => sum + (b['total_paise'] as int)), order.totalPaise);

    final firstBill = bills.first;
    final cash = await billing.recordBillPayment(actor: owner,
      billId: firstBill['id'] as String, idempotencyKey: 'split-cash',
      method: 'cash', amountPaise: 5000);
    expect(await billing.recordBillPayment(actor: owner,
      billId: firstBill['id'] as String, idempotencyKey: 'split-cash',
      method: 'cash', amountPaise: 5000), cash);
    await billing.recordBillPayment(actor: owner, billId: firstBill['id'] as String,
      idempotencyKey: 'split-upi', method: 'upi', amountPaise: 5500,
      referenceNumber: 'UPI-123');
    final secondBill = bills.last;
    await billing.recordBillPayment(actor: owner, billId: secondBill['id'] as String,
      idempotencyKey: 'split-card', method: 'card', amountPaise: secondBill['total_paise'] as int);
    expect((await orders.getOrders(actor: owner)).single['payment_status'], 'paid');
    expect(await orders.getOrderPayments(order.id, actor: owner), hasLength(3));
    expect((await billing.getSplitBills(order.id, actor: owner)).every((b) => b['status'] == 'paid'), isTrue);
  });

  test('rejects split allocations that omit or over-allocate source quantities', () async {
    final order = await orders.createOrder(actor: owner, idempotencyKey: 'invalid-split-order',
      orderType: 'takeaway', lines: [OrderLineInput(menuItemId: teaId, quantityMilli: 2000)]);
    final item = (await orders.getOrderItems(order.id, actor: owner)).single;
    await expectLater(billing.createSplitBills(actor: owner, orderId: order.id,
      idempotencyKey: 'incomplete-split', bills: [
        [SplitBillLineInput(orderItemId: item['id'] as String, quantityMilli: 1000)],
        [SplitBillLineInput(orderItemId: item['id'] as String, quantityMilli: 500)],
      ]), throwsA(isA<ArgumentError>()));
  });

  test('rejects split-bill creation for staff without payment permission', () async {
    await auth.createStaff(
      actor: owner,
      displayName: 'Floor Manager',
      pin: '2345',
      role: 'manager',
    );
    final manager = await auth.signIn(displayName: 'Floor Manager', pin: '2345');
    final order = await orders.createOrder(
      actor: owner,
      idempotencyKey: 'permission-split-order',
      orderType: 'takeaway',
      lines: [OrderLineInput(menuItemId: teaId, quantityMilli: 2000)],
    );
    final item = (await orders.getOrderItems(order.id, actor: owner)).single;

    await expectLater(
      billing.createSplitBills(
        actor: manager,
        orderId: order.id,
        idempotencyKey: 'unauthorized-split',
        bills: [
          [SplitBillLineInput(orderItemId: item['id'] as String, quantityMilli: 1000)],
          [SplitBillLineInput(orderItemId: item['id'] as String, quantityMilli: 1000)],
        ],
      ),
      throwsA(isA<AuthException>()),
    );
    expect(await billing.getSplitBills(order.id, actor: owner), isEmpty);
  });

  test('records receipt print history and prevents duplicate print records', () async {
    final order = await orders.createOrder(actor: owner, idempotencyKey: 'receipt-order',
      orderType: 'takeaway', lines: [OrderLineInput(menuItemId: teaId, quantityMilli: 1000)]);
    await billing.recordReceiptPrint(actor: owner, orderId: order.id,
      format: 'pdf', idempotencyKey: 'receipt-print-1');
    await billing.recordReceiptPrint(actor: owner, orderId: order.id,
      format: 'pdf', idempotencyKey: 'receipt-print-1');
    expect(await billing.getReceiptPrintHistory(order.id, actor: owner), hasLength(1));
    final queued = await (await database.database).query(
      'sync_queue',
      where: 'entity_type = ? AND entity_id = ?',
      whereArgs: ['receipt_print', (await billing.getReceiptPrintHistory(order.id, actor: owner)).single['id']],
    );
    expect(queued, hasLength(1));
    expect(queued.single['status'], 'pending');
  });
  test('rejects receipt printing for staff without bill amount access', () async {
    await auth.createStaff(
      actor: owner,
      displayName: 'Floor Server',
      pin: '3456',
      role: 'server',
    );
    final server = await auth.signIn(displayName: 'Floor Server', pin: '3456');
    final order = await orders.createOrder(
      actor: owner,
      idempotencyKey: 'restricted-receipt-order',
      orderType: 'takeaway',
      lines: [OrderLineInput(menuItemId: teaId, quantityMilli: 1000)],
    );

    await expectLater(
      billing.recordReceiptPrint(
        actor: server,
        orderId: order.id,
        format: 'pdf',
        idempotencyKey: 'restricted-receipt-print',
      ),
      throwsA(isA<AuthException>()),
    );
    expect(await billing.getReceiptPrintHistory(order.id, actor: owner), isEmpty);
  });

  test('blocks restricted staff from reading split bill and payment details', () async {
    await auth.createStaff(
      actor: owner,
      displayName: 'Floor Server',
      pin: '6789',
      role: 'server',
    );
    final server = await auth.signIn(displayName: 'Floor Server', pin: '6789');
    final order = await orders.createOrder(
      actor: owner,
      idempotencyKey: 'restricted-bill-read-order',
      orderType: 'takeaway',
      lines: [OrderLineInput(menuItemId: teaId, quantityMilli: 2000)],
    );
    final item = (await orders.getOrderItems(order.id, actor: owner)).single;
    final bills = await billing.createSplitBills(
      actor: owner,
      orderId: order.id,
      idempotencyKey: 'restricted-bill-read-split',
      bills: [
        [SplitBillLineInput(orderItemId: item['id'] as String, quantityMilli: 1000)],
        [SplitBillLineInput(orderItemId: item['id'] as String, quantityMilli: 1000)],
      ],
    );
    final billId = bills.first['id'] as String;
    await billing.recordBillPayment(
      actor: owner,
      billId: billId,
      idempotencyKey: 'restricted-bill-read-payment',
      method: 'cash',
      amountPaise: 100,
    );

    await expectLater(
      billing.getSplitBills(order.id, actor: server),
      throwsA(isA<AuthException>()),
    );
    await expectLater(
      billing.getSplitBillItems(billId, actor: server),
      throwsA(isA<AuthException>()),
    );
    await expectLater(
      billing.getBillPayments(billId, actor: server),
      throwsA(isA<AuthException>()),
    );
    await expectLater(
      billing.getBillPaidPaise(billId, actor: server),
      throwsA(isA<AuthException>()),
    );
    await expectLater(
      billing.getReceiptPrintHistory(order.id, actor: server),
      throwsA(isA<AuthException>()),
    );
  });

  test('supports three independently allocated bills', () async {
    final order = await orders.createOrder(
      actor: owner,
      idempotencyKey: 'three-way-split-order',
      orderType: 'takeaway',
      lines: [OrderLineInput(menuItemId: teaId, quantityMilli: 3000)],
    );
    final item = (await orders.getOrderItems(order.id, actor: owner)).single;
    final bills = await billing.createSplitBills(
      actor: owner,
      orderId: order.id,
      idempotencyKey: 'three-way-split-request',
      bills: [
        [SplitBillLineInput(orderItemId: item['id'] as String, quantityMilli: 1000)],
        [SplitBillLineInput(orderItemId: item['id'] as String, quantityMilli: 1000)],
        [SplitBillLineInput(orderItemId: item['id'] as String, quantityMilli: 1000)],
      ],
    );
    expect(bills, hasLength(3));
    expect(bills.fold<int>(0, (sum, bill) => sum + (bill['total_paise'] as int)),
      order.totalPaise);

    final firstBill = bills.first;
    final firstTotal = firstBill['total_paise'] as int;
    await billing.recordBillPayment(
      actor: owner,
      billId: firstBill['id'] as String,
      idempotencyKey: 'e2e-first-cash',
      method: 'cash',
      amountPaise: 100,
    );
    expect(await billing.getBillPaidPaise(firstBill['id'] as String, actor: owner), 100);
    expect(firstTotal - await billing.getBillPaidPaise(firstBill['id'] as String, actor: owner),
      firstTotal - 100);
    await billing.recordBillPayment(
      actor: owner,
      billId: firstBill['id'] as String,
      idempotencyKey: 'e2e-first-upi',
      method: 'upi',
      amountPaise: firstTotal - 100,
      referenceNumber: 'UPI-E2E-1',
    );
    for (var i = 1; i < bills.length; i++) {
      await billing.recordBillPayment(
        actor: owner,
        billId: bills[i]['id'] as String,
        idempotencyKey: 'e2e-card-$i',
        method: 'card',
        amountPaise: bills[i]['total_paise'] as int,
        referenceNumber: 'CARD-E2E-$i',
      );
    }
    expect((await orders.getOrders(actor: owner)).single['payment_status'], 'paid');
    expect((await billing.getSplitBills(order.id, actor: owner)).every((bill) => bill['status'] == 'paid'), isTrue);
    await billing.recordReceiptPrint(
      actor: owner,
      orderId: order.id,
      billId: firstBill['id'] as String,
      format: 'thermal',
      idempotencyKey: 'e2e-thermal-receipt',
    );
    expect(await billing.getReceiptPrintHistory(order.id, actor: owner), hasLength(1));
  });

  test('distributes order discount, GST adjustment and service charge exactly across bills', () async {
    final order = await orders.createOrder(actor: owner, idempotencyKey: 'adjusted-split-order',
      orderType: 'takeaway',
      lines: [OrderLineInput(menuItemId: teaId, quantityMilli: 2000)],
      discountPaise: 1000, serviceChargePaise: 500);
    final item = (await orders.getOrderItems(order.id, actor: owner)).single;
    final bills = await billing.createSplitBills(actor: owner, orderId: order.id,
      idempotencyKey: 'adjusted-split-request', bills: [
        [SplitBillLineInput(orderItemId: item['id'] as String, quantityMilli: 1000)],
        [SplitBillLineInput(orderItemId: item['id'] as String, quantityMilli: 1000)],
      ]);
    expect(bills.fold<int>(0, (sum, b) => sum + (b['total_paise'] as int)), order.totalPaise);
    expect(bills.fold<int>(0, (sum, b) => sum + (b['discount_paise'] as int)), 1000);
    expect(bills.fold<int>(0, (sum, b) => sum + (b['tax_adjustment_paise'] as int)), 50);
    expect(bills.fold<int>(0, (sum, b) => sum + (b['service_charge_paise'] as int)), 500);
  });

}
