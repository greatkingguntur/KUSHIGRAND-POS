import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:kushigrand_pos/data/app_database.dart';
import 'package:kushigrand_pos/data/auth_repository.dart';
import 'package:kushigrand_pos/data/dining_table_repository.dart';
import 'package:kushigrand_pos/data/menu_repository.dart';
import 'package:kushigrand_pos/data/order_repository.dart';

void main() {
  late AppDatabase database;
  late AuthRepository auth;
  late AuthSession owner;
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
    auth = AuthRepository(database);
    await auth.bootstrapOwner(displayName: 'Owner', pin: '1234');
    owner = await auth.signIn(displayName: 'Owner', pin: '1234');
    tables = DiningTableRepository(database);
    orders = OrderRepository(database);
    itemId = await MenuRepository(database).saveMenuItem(
      actor: owner, name: 'Idli', pricePaise: 3000,
      taxRateBasisPoints: 500, isVegetarian: true,
    );
  });

  tearDown(() async => database.close());

  test('owner can create, edit and deactivate a table with audit and sync records', () async {
    final id = await tables.saveTable(actor: owner, name: 'T1', capacity: 4);
    expect((await tables.getTables()).single['name'], 'T1');
    await tables.saveTable(actor: owner, id: id, name: 'Window 1', capacity: 6);
    expect((await tables.getTables()).single['capacity'], 6);
    await tables.setTableActive(actor: owner, tableId: id, active: false);
    expect((await tables.getAvailableTables()), isEmpty);
    final db = await database.database;
    expect(await db.query('audit_logs', where: 'entity_type = ?', whereArgs: ['dining_table']), hasLength(3));
    expect(await db.query('sync_queue', where: 'entity_type = ?', whereArgs: ['dining_table']), hasLength(3));
  });

  test('table with active order cannot be deactivated and is not available twice', () async {
    final id = await tables.saveTable(actor: owner, name: 'T2', capacity: 2);
    expect((await tables.getAvailableTables()).map((row) => row['id']), contains(id));
    await orders.createOrder(actor: owner, idempotencyKey: 'table-order-1',
      orderType: 'dine_in', tableId: id,
      lines: [OrderLineInput(menuItemId: itemId, quantityMilli: 1000)]);
    expect(await tables.getAvailableTables(), isEmpty);
    await expectLater(tables.setTableActive(actor: owner, tableId: id, active: false),
      throwsA(isA<StateError>()));
  });

  test('dine-in order requires an active available table and prevents double booking', () async {
    await expectLater(
      orders.createOrder(actor: owner, idempotencyKey: 'missing-table',
        orderType: 'dine_in',
        lines: [OrderLineInput(menuItemId: itemId, quantityMilli: 1000)]),
      throwsA(isA<ArgumentError>()),
    );

    final firstTable = await tables.saveTable(actor: owner, name: 'T5', capacity: 4);
    await tables.setTableActive(actor: owner, tableId: firstTable, active: false);
    await expectLater(
      orders.createOrder(actor: owner, idempotencyKey: 'inactive-table',
        orderType: 'dine_in', tableId: firstTable,
        lines: [OrderLineInput(menuItemId: itemId, quantityMilli: 1000)]),
      throwsA(isA<StateError>()),
    );

    await tables.setTableActive(actor: owner, tableId: firstTable, active: true);
    final firstOrder = await orders.createOrder(actor: owner, idempotencyKey: 'table-booking-1',
      orderType: 'dine_in', tableId: firstTable,
      lines: [OrderLineInput(menuItemId: itemId, quantityMilli: 1000)]);
    expect(firstOrder.id, isNotEmpty);

    await expectLater(
      orders.createOrder(actor: owner, idempotencyKey: 'table-booking-2',
        orderType: 'dine_in', tableId: firstTable,
        lines: [OrderLineInput(menuItemId: itemId, quantityMilli: 1000)]),
      throwsA(isA<StateError>()),
    );
    await expectLater(
      orders.createOrder(actor: owner, idempotencyKey: 'takeaway-with-table',
        orderType: 'takeaway', tableId: firstTable,
        lines: [OrderLineInput(menuItemId: itemId, quantityMilli: 1000)]),
      throwsA(isA<ArgumentError>()),
    );

    expect(await (await database.database).query('orders'), hasLength(1));
  });

  test('inactive staff cannot create tables', () async {
    final staffId = await auth.createStaff(
      actor: owner, displayName: 'Manager', pin: '5678', role: 'manager',
    );
    final manager = await auth.signIn(displayName: 'Manager', pin: '5678');
    await expectLater(tables.saveTable(actor: manager, name: 'T3', capacity: 2),
      throwsA(isA<AuthException>()));
    expect(await (await database.database).query('dining_tables'), isEmpty);
    expect(staffId, isNotEmpty);
  });

  test('rejects invalid table names and capacities', () async {
    await expectLater(tables.saveTable(actor: owner, name: ' ', capacity: 2),
      throwsA(isA<ArgumentError>()));
    await expectLater(tables.saveTable(actor: owner, name: 'T4', capacity: 0),
      throwsA(isA<ArgumentError>()));
    expect(await (await database.database).query('dining_tables'), isEmpty);
  });
}
