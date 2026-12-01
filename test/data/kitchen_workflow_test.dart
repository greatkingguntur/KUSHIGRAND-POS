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
    itemId = await MenuRepository(database).saveMenuItem(
      actor: owner, name: 'Idli', pricePaise: 3000, taxRateBasisPoints: 500,
      isVegetarian: true,
    );
    orders = OrderRepository(database);
  });

  tearDown(() async => database.close());

  test('KOT advances queued to preparing to ready to served atomically', () async {
    final order = await orders.createOrder(
      actor: owner, idempotencyKey: 'kot-order-1', orderType: 'takeaway',
      lines: [OrderLineInput(menuItemId: itemId, quantityMilli: 2000)],
    );
    final db = await database.database;
    final ticket = (await db.query('kot_tickets')).single;
    final ticketId = ticket['id'] as String;

    expect((await orders.getKitchenTickets()).single['kot_status'], 'queued');
    await orders.updateKitchenTicketStatus(actor: owner, ticketId: ticketId, status: 'preparing');
    expect((await orders.getKitchenTickets()).single['kot_status'], 'preparing');
    expect((await orders.getOrders()).single['status'], 'preparing');
    expect((await orders.getKitchenTicketItems(ticketId)).single['status'], 'preparing');

    await orders.updateKitchenTicketStatus(actor: owner, ticketId: ticketId, status: 'ready');
    expect((await orders.getOrders()).single['status'], 'ready');
    await orders.updateKitchenTicketStatus(actor: owner, ticketId: ticketId, status: 'served');
    expect((await orders.getOrders()).single['status'], 'served');
    expect(await orders.getKitchenTickets(), isEmpty);
    expect((await orders.getKitchenTickets(activeOnly: false)).single['kot_status'], 'served');

    expect((await db.query('sync_queue', where: 'entity_type = ?', whereArgs: ['kot_ticket'])), hasLength(3));
    expect((await db.query('audit_logs', where: 'action = ?', whereArgs: ['kot_status_changed'])), hasLength(3));
    expect(order.id, isNotEmpty);
  });

  test('new orders create one KOT per assigned kitchen station', () async {
    final stations = await database.database;
    const drinksStationId = 'drinks-station';
    await stations.insert('kitchen_stations', {
      'id': drinksStationId,
      'name': 'Drinks',
      'is_active': 1,
      'sort_order': 2,
      'created_at_utc_ms': 1,
      'updated_at_utc_ms': 1,
    });
    await stations.insert('menu_item_kitchen_stations', {
      'menu_item_id': itemId,
      'station_id': drinksStationId,
      'updated_at_utc_ms': 1,
    });
    final foodItemId = await MenuRepository(database).saveMenuItem(
      actor: owner, name: 'Dosa', pricePaise: 5000,
      taxRateBasisPoints: 500, isVegetarian: true,
    );
    await orders.createOrder(
      actor: owner,
      idempotencyKey: 'multi-station-order',
      orderType: 'dine_in',
      lines: [
        OrderLineInput(menuItemId: itemId, quantityMilli: 1000),
        OrderLineInput(menuItemId: foodItemId, quantityMilli: 2000),
      ],
    );
    final tickets = await stations.rawQuery(
      'SELECT station_id, ticket_number, fired_at_utc_ms, prep_target_minutes FROM kot_tickets ORDER BY station_id');
    expect(tickets, hasLength(2));
    expect(tickets.map((row) => row['station_id']).toSet(),
        containsAll([drinksStationId, (await stations.query('kitchen_stations',
          columns: ['id'], where: 'name = ?', whereArgs: ['Main Kitchen'])).single['id']]));
    expect(tickets.every((row) => row['fired_at_utc_ms'] != null), isTrue);
    expect(tickets.every((row) => row['prep_target_minutes'] == 15), isTrue);
    expect(tickets.map((row) => row['ticket_number']).toSet(), hasLength(2));
    expect(await stations.query('kot_ticket_events',
      where: 'event_type = ?', whereArgs: ['fired']), hasLength(2));
  });

  test('KOT rejects skipped or repeated transitions without changing state', () async {
    await orders.createOrder(
      actor: owner, idempotencyKey: 'kot-order-2', orderType: 'takeaway',
      lines: [OrderLineInput(menuItemId: itemId, quantityMilli: 1000)],
    );
    final ticket = (await (await database.database).query('kot_tickets')).single;
    final ticketId = ticket['id'] as String;
    await expectLater(
      orders.updateKitchenTicketStatus(actor: owner, ticketId: ticketId, status: 'ready'),
      throwsA(isA<StateError>()),
    );
    expect((await orders.getKitchenTickets()).single['kot_status'], 'queued');
    expect(await (await database.database).query('sync_queue',
      where: 'entity_type = ?', whereArgs: ['kot_ticket']), isEmpty);
  });

  test('KOT updates are rejected for inactive staff', () async {
    final staffId = await auth.createStaff(
      actor: owner, displayName: 'Kitchen', pin: '5678', role: 'kitchen',
    );
    final kitchen = await auth.signIn(displayName: 'Kitchen', pin: '5678');
    await orders.createOrder(
      actor: owner, idempotencyKey: 'kot-order-3', orderType: 'takeaway',
      lines: [OrderLineInput(menuItemId: itemId, quantityMilli: 1000)],
    );
    final ticket = (await (await database.database).query('kot_tickets')).single;
    await auth.setStaffActive(actor: owner, userId: staffId, active: false);
    await expectLater(
      orders.updateKitchenTicketStatus(actor: kitchen, ticketId: ticket['id'] as String, status: 'preparing'),
      throwsA(isA<AuthException>()),
    );
  });
}
