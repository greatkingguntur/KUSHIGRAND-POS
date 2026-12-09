import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:kushigrand_pos/data/app_database.dart';
import 'package:kushigrand_pos/data/auth_repository.dart';
import 'package:kushigrand_pos/data/dashboard_repository.dart';
import 'package:kushigrand_pos/data/dining_table_repository.dart';
import 'package:kushigrand_pos/data/menu_repository.dart';
import 'package:kushigrand_pos/data/order_repository.dart';

void main() {
  late AppDatabase database;
  late AuthSession owner;
  late DashboardRepository dashboard;
  late DiningTableRepository tables;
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
    dashboard = DashboardRepository(database);
    tables = DiningTableRepository(database);
    orders = OrderRepository(database);
    itemId = await MenuRepository(database).saveMenuItem(
      actor: owner, name: 'Idli', pricePaise: 3000,
      taxRateBasisPoints: 500, isVegetarian: true,
    );
  });

  tearDown(() async => database.close());

  test('reports captured sales, today orders, occupied tables and pending KOTs', () async {
    final tableId = await tables.saveTable(actor: owner, name: 'T1', capacity: 4);
    final dineIn = await orders.createOrder(
      actor: owner, idempotencyKey: 'dashboard-dinein',
      orderType: 'dine_in', tableId: tableId,
      lines: [OrderLineInput(menuItemId: itemId, quantityMilli: 1000)],
    );
    final takeaway = await orders.createOrder(
      actor: owner, idempotencyKey: 'dashboard-takeaway',
      orderType: 'takeaway',
      lines: [OrderLineInput(menuItemId: itemId, quantityMilli: 2000)],
    );
    await orders.recordPayment(
      actor: owner, orderId: dineIn.id, idempotencyKey: 'dashboard-payment',
      method: 'cash', amountPaise: dineIn.totalPaise,
    );

    final result = await dashboard.getSnapshot(actor: owner);
    expect(result['sales_paise'], dineIn.totalPaise);
    expect(result['order_count'], 2);
    expect(result['open_orders'], 2);
    expect(result['occupied_tables'], 1);
    expect(result['pending_kots'], 2);
    final recent = result['recent_orders'] as List<Map<String, Object?>>;
    expect(recent, hasLength(2));
    expect(recent.map((row) => row['id']), containsAll([dineIn.id, takeaway.id]));
  });


  test('hides financial dashboard fields from staff without sales permission', () async {
    final order = await orders.createOrder(
      actor: owner, idempotencyKey: 'dashboard-server-order',
      orderType: 'takeaway',
      lines: [OrderLineInput(menuItemId: itemId, quantityMilli: 1000)],
    );
    await orders.recordPayment(
      actor: owner, orderId: order.id, idempotencyKey: 'dashboard-server-payment',
      method: 'cash', amountPaise: order.totalPaise,
    );
    final auth = AuthRepository(database);
    await auth.createStaff(actor: owner, displayName: 'Dashboard Server',
      pin: '6790', role: 'server');
    final server = await auth.signIn(displayName: 'Dashboard Server', pin: '6790');

    final result = await dashboard.getSnapshot(actor: server);
    expect(result['order_count'], 1);
    expect(result['sales_paise'], isNull);
    final recent = result['recent_orders'] as List<Map<String, Object?>>;
    expect(recent, hasLength(1));
    expect(recent.single, isNot(contains('total_paise')));
    expect(recent.single, isNot(contains('payment_status')));
  });

  test('does not count failed or pending payments as collected sales', () async {
    final order = await orders.createOrder(
      actor: owner, idempotencyKey: 'dashboard-unpaid',
      orderType: 'takeaway',
      lines: [OrderLineInput(menuItemId: itemId, quantityMilli: 1000)],
    );
    final db = await database.database;
    final deviceId = (await db.query('devices')).single['id'] as String;
    final now = DateTime.now().toUtc().millisecondsSinceEpoch;
    for (final entry in [('pending', 'pending'), ('failed', 'failed')]) {
      await db.insert('payments', {
        'id': 'payment-${entry.$1}', 'order_id': order.id,
        'payment_method': 'cash', 'amount_paise': 1000,
        'status': entry.$2, 'idempotency_key': 'dashboard-${entry.$1}',
        'device_id': deviceId, 'created_at_utc_ms': now,
      });
    }
    final result = await dashboard.getSnapshot(actor: owner);
    expect(result['sales_paise'], 0);
  });
}
