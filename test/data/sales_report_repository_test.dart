import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:kushigrand_pos/data/app_database.dart';
import 'package:kushigrand_pos/data/auth_repository.dart';
import 'package:kushigrand_pos/data/menu_repository.dart';
import 'package:kushigrand_pos/data/order_repository.dart';
import 'package:kushigrand_pos/data/sales_report_repository.dart';
import 'package:kushigrand_pos/data/auth_repository.dart';

void main() {
  late AppDatabase database;
  late AuthSession owner;
  late OrderRepository orders;
  late String itemId;

  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  setUp(() async {
    database = AppDatabase(databasePath: inMemoryDatabasePath);
    await database.database;
    final auth = AuthRepository(database);
    await auth.bootstrapOwner(displayName: 'Owner', pin: '1234');
    owner = await auth.signIn(displayName: 'Owner', pin: '1234');
    orders = OrderRepository(database);
    itemId = await MenuRepository(database).saveMenuItem(
      actor: owner, name: 'Idli', pricePaise: 3000,
      taxRateBasisPoints: 500, isVegetarian: true,
    );
  });

  tearDown(() async => database.close());

  test('reports captured collections, refunds and payment methods in date range', () async {
    final first = await orders.createOrder(
      actor: owner, idempotencyKey: 'report-cash-order', orderType: 'takeaway',
      lines: [OrderLineInput(menuItemId: itemId, quantityMilli: 1000)],
    );
    await orders.recordPayment(
      actor: owner, orderId: first.id, idempotencyKey: 'report-cash-payment',
      method: 'cash', amountPaise: first.totalPaise,
    );
    final second = await orders.createOrder(
      actor: owner, idempotencyKey: 'report-upi-order', orderType: 'takeaway',
      lines: [OrderLineInput(menuItemId: itemId, quantityMilli: 2000)],
    );
    await orders.recordPayment(
      actor: owner, orderId: second.id, idempotencyKey: 'report-upi-payment',
      method: 'upi', amountPaise: second.totalPaise,
    );
    await orders.refundOrder(actor: owner, orderId: second.id, reason: 'Customer request');

    final third = await orders.createOrder(
      actor: owner, idempotencyKey: 'report-razorpay-order', orderType: 'takeaway',
      lines: [OrderLineInput(menuItemId: itemId, quantityMilli: 1000)],
    );
    await orders.recordPayment(
      actor: owner, orderId: third.id, idempotencyKey: 'report-razorpay-payment',
      method: 'other', paymentProvider: 'razorpay',
      amountPaise: third.totalPaise, referenceNumber: 'pay_test_report',
    );

    final today = DateTime.now();
    final report = await SalesReportRepository(database).getReport(
      actor: owner, startDate: today, endDate: today,
    );
    expect(report['captured_paise'], first.totalPaise + second.totalPaise + third.totalPaise);
    expect(report['refunded_paise'], second.totalPaise);
    expect(report['net_paise'], first.totalPaise + third.totalPaise);
    expect(report['order_count'], 3);
    expect(report['cancelled_count'], 0);
    final methods = report['payment_methods'] as List<Map<String, Object?>>;
    expect(methods.map((row) => row['payment_method']), containsAll(['cash', 'upi', 'razorpay']));
    final razorpay = methods.singleWhere((row) => row['payment_method'] == 'razorpay');
    expect(razorpay['captured_paise'], third.totalPaise);
    expect(razorpay['net_paise'], third.totalPaise);
    final upi = methods.singleWhere((row) => row['payment_method'] == 'upi');
    expect(upi['refunded_paise'], second.totalPaise);
    expect(upi['net_paise'], 0);
  });

  test('blocks staff without sales amount permission from reading reports', () async {
    final auth = AuthRepository(database);
    await auth.createStaff(
      actor: owner,
      displayName: 'Report Server',
      pin: '6789',
      role: 'server',
    );
    final server = await auth.signIn(displayName: 'Report Server', pin: '6789');
    final today = DateTime.now();
    await expectLater(
      SalesReportRepository(database).getReport(
        actor: server, startDate: today, endDate: today,
      ),
      throwsA(isA<AuthException>()),
    );
  });

  test('rejects an inverted date range', () async {
    final today = DateTime.now();
    await expectLater(
      SalesReportRepository(database).getReport(
        actor: owner, startDate: today, endDate: today.subtract(const Duration(days: 1)),
      ),
      throwsArgumentError,
    );
  });
}
