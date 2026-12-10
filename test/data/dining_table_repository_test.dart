import 'dart:convert';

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

  test('section and assignable-server reads require active table-view access', () async {
    final serverId = await auth.createStaff(
      actor: owner, displayName: 'Read Restricted Kitchen', pin: '5678', role: 'kitchen',
    );
    final server = await auth.signIn(displayName: 'Read Restricted Kitchen', pin: '5678');

    await expectLater(tables.getSections(actor: server),
      throwsA(isA<AuthException>()));
    await expectLater(tables.getAssignableServers(actor: server),
      throwsA(isA<AuthException>()));

    await auth.setStaffActive(actor: owner, userId: serverId, active: false);
    await expectLater(tables.getSections(actor: server),
      throwsA(isA<AuthException>()));
    await expectLater(tables.getAssignableServers(actor: server),
      throwsA(isA<AuthException>()));

    expect(await tables.getSections(actor: owner), isA<List<Map<String, Object?>>>());
    expect(await tables.getAssignableServers(actor: owner), isA<List<Map<String, Object?>>>());
  });

  test('deleted table name can be reused without unique constraint failure', () async {
    final originalId = await tables.saveTable(actor: owner, name: 'T03', capacity: 2);
    await tables.deleteTable(actor: owner, tableId: originalId);

    final recreatedId = await tables.saveTable(actor: owner, name: 'T03', capacity: 4);
    expect(recreatedId, originalId);
    final active = await tables.getTables(actor: owner, );
    expect(active.where((row) => row['name'] == 'T03'), hasLength(1));
    expect(active.single['capacity'], 4);
  });

  test('soft deleting a standard table compacts active Table N names and syncs renames', () async {
    final first = await tables.saveTable(actor: owner, name: 'Table 1', capacity: 2);
    final second = await tables.saveTable(actor: owner, name: 'Table 2', capacity: 2);
    final third = await tables.saveTable(actor: owner, name: 'Table 3', capacity: 2);
    await tables.saveTable(actor: owner, name: 'VIP Room', capacity: 4);

    await tables.deleteTable(actor: owner, tableId: second);

    final active = await tables.getTables(actor: owner);
    expect(active.map((row) => row['name']).toSet(), {'Table 1', 'Table 2', 'VIP Room'});
    expect(active.firstWhere((row) => row['id'] == first)['name'], 'Table 1');
    expect(active.firstWhere((row) => row['id'] == third)['name'], 'Table 2');

    final db = await database.database;
    final deleted = await db.query('dining_tables', where: 'id = ?', whereArgs: [second], limit: 1);
    expect(deleted.single['is_active'], 0);
    expect(deleted.single['name'], startsWith('__deleted_table__'));
    final queuedRenames = await db.query('sync_queue',
      where: "entity_type = 'dining_table' AND entity_id = ?", whereArgs: [third]);
    expect(queuedRenames, isNotEmpty);
    expect(queuedRenames.any((row) => jsonDecode(row['payload_json'] as String)['name'] == 'Table 2'), isTrue);
  });

  test('bulk create reactivates previously deleted table names', () async {
    final originalId = await tables.saveTable(actor: owner, name: 'T01', capacity: 2);
    await tables.deleteTable(actor: owner, tableId: originalId);

    final count = await tables.createTablesBulk(actor: owner, tables: [
      {'name': 'T01', 'capacity': 2, 'shape': 'square', 'position_x': 0.0, 'position_y': 0.0},
      {'name': 'T02', 'capacity': 2, 'shape': 'square', 'position_x': 0.5, 'position_y': 0.0},
    ]);
    expect(count, 2);
    final active = await tables.getTables(actor: owner, );
    expect(active.map((row) => row['name']).toSet(), {'T01', 'T02'});
    expect(active.firstWhere((row) => row['name'] == 'T01')['id'], originalId);
  });

  test('owner can create, edit and deactivate a table with audit and sync records', () async {
    final id = await tables.saveTable(actor: owner, name: 'T1', capacity: 4);
    expect((await tables.getTables(actor: owner, )).single['name'], 'T1');
    await tables.saveTable(actor: owner, id: id, name: 'Window 1', capacity: 6);
    expect((await tables.getTables(actor: owner, )).single['capacity'], 6);
    await tables.setTableActive(actor: owner, tableId: id, active: false);
    expect((await tables.getAvailableTables(actor: owner)), isEmpty);
    final db = await database.database;
    expect(await db.query('audit_logs', where: 'entity_type = ?', whereArgs: ['dining_table']), hasLength(3));
    expect(await db.query('sync_queue', where: 'entity_type = ?', whereArgs: ['dining_table']), hasLength(3));
  });

  test('table with active order cannot be deactivated and is not available twice', () async {
    final id = await tables.saveTable(actor: owner, name: 'T2', capacity: 2);
    expect((await tables.getAvailableTables(actor: owner)).map((row) => row['id']), contains(id));
    await orders.createOrder(actor: owner, idempotencyKey: 'table-order-1',
      orderType: 'dine_in', tableId: id,
      lines: [OrderLineInput(menuItemId: itemId, quantityMilli: 1000)]);
    expect(await tables.getAvailableTables(actor: owner), isEmpty);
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


  test('booked reservations protect tables from walk-in orders during the dining window', () async {
    final reservedTable = await tables.saveTable(actor: owner, name: 'R1', capacity: 2);
    final freeTable = await tables.saveTable(actor: owner, name: 'R2', capacity: 2);
    await tables.createReservation(
      actor: owner,
      idempotencyKey: 'walk-in-reservation-protection',
      guestName: 'Reserved Guest',
      partySize: 2,
      reservationAt: DateTime.now().add(const Duration(minutes: 30)),
      tableId: reservedTable,
    );

    await expectLater(
      orders.createOrder(
        actor: owner,
        idempotencyKey: 'walk-in-on-reserved-table',
        orderType: 'dine_in',
        tableId: reservedTable,
        lines: [OrderLineInput(menuItemId: itemId, quantityMilli: 1000)],
      ),
      throwsA(isA<StateError>()),
    );

    final allowed = await orders.createOrder(
      actor: owner,
      idempotencyKey: 'walk-in-on-free-table',
      orderType: 'dine_in',
      tableId: freeTable,
      lines: [OrderLineInput(menuItemId: itemId, quantityMilli: 1000)],
    );
    expect(allowed.id, isNotEmpty);
  });

  test('multi-table reservation protects every assigned table from walk-in orders', () async {
    final primary = await tables.saveTable(actor: owner, name: 'M1', capacity: 2);
    final secondary = await tables.saveTable(actor: owner, name: 'M2', capacity: 2);
    await tables.createReservation(
      actor: owner,
      idempotencyKey: 'multi-table-walk-in-protection',
      guestName: 'Large Party',
      partySize: 4,
      reservationAt: DateTime.now().add(const Duration(minutes: 45)),
      tableIds: [primary, secondary],
    );

    await expectLater(
      orders.createOrder(
        actor: owner,
        idempotencyKey: 'walk-in-on-secondary-reserved-table',
        orderType: 'dine_in',
        tableId: secondary,
        lines: [OrderLineInput(menuItemId: itemId, quantityMilli: 1000)],
      ),
      throwsA(isA<StateError>()),
    );
  });

  test('walk-in order is allowed when the booked reservation is outside its dining window', () async {
    final tableId = await tables.saveTable(actor: owner, name: 'R3', capacity: 2);
    await tables.createReservation(
      actor: owner,
      idempotencyKey: 'distant-reservation-does-not-block',
      guestName: 'Later Guest',
      partySize: 2,
      reservationAt: DateTime.now().add(const Duration(hours: 3)),
      tableId: tableId,
    );

    final order = await orders.createOrder(
      actor: owner,
      idempotencyKey: 'walk-in-before-distant-reservation',
      orderType: 'dine_in',
      tableId: tableId,
      lines: [OrderLineInput(menuItemId: itemId, quantityMilli: 1000)],
    );
    expect(order.id, isNotEmpty);
  });

  test('inactive staff cannot create tables', () async {
    final staffId = await auth.createStaff(
      actor: owner, displayName: 'Manager', pin: '5678', role: 'manager',
    );
    final manager = await auth.signIn(displayName: 'Manager', pin: '5678');
    await auth.setStaffActive(actor: owner, userId: staffId, active: false);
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

  test('sections, floor-plan metadata and operational states are persisted', () async {
    final sectionId = await tables.saveSection(actor: owner, name: 'Patio');
    final id = await tables.saveTable(actor: owner, name: 'P1', capacity: 4,
      sectionId: sectionId, shape: 'round', positionX: 0.35, positionY: 0.6);
    final row = (await tables.getTables(actor: owner, sectionId: sectionId)).single;
    expect(row['section_name'], 'Patio');
    expect(row['shape'], 'round');
    expect((row['position_x'] as num).toDouble(), 0.35);
    await tables.setOperationalStatus(actor: owner, tableId: id, status: 'cleaning');
    expect((await tables.getTables(actor: owner, sectionId: sectionId)).single['operational_status'], 'cleaning');
    await tables.setOperationalStatus(actor: owner, tableId: id, status: 'ready');
  });

  test('reservation idempotency, capacity and status transitions are enforced', () async {
    final id = await tables.saveTable(actor: owner, name: 'R1', capacity: 2);
    final at = DateTime.now().add(const Duration(days: 1));
    final reservationId = await tables.createReservation(actor: owner,
      idempotencyKey: 'reservation-test-1', guestName: 'Guest', partySize: 2,
      reservationAt: at, tableId: id);
    final repeated = await tables.createReservation(actor: owner,
      idempotencyKey: 'reservation-test-1', guestName: 'Guest', partySize: 2,
      reservationAt: at, tableId: id);
    expect(repeated, reservationId);
    await expectLater(tables.createReservation(actor: owner,
      idempotencyKey: 'reservation-test-2', guestName: 'Second', partySize: 2,
      reservationAt: at.add(const Duration(minutes: 30)), tableId: id),
      throwsA(isA<StateError>()));
    await tables.updateReservationStatus(actor: owner, reservationId: reservationId, status: 'seated');
    expect((await tables.getReservations(actor: owner, from: at.subtract(const Duration(hours: 1)),
      to: at.add(const Duration(hours: 1)))).single['status'], 'seated');
  });

  test('active order can be transferred only to an available table', () async {
    final from = await tables.saveTable(actor: owner, name: 'A1', capacity: 4);
    final to = await tables.saveTable(actor: owner, name: 'A2', capacity: 4);
    final order = await orders.createOrder(actor: owner, idempotencyKey: 'transfer-order',
      orderType: 'dine_in', tableId: from,
      lines: [OrderLineInput(menuItemId: itemId, quantityMilli: 1000)]);
    await tables.transferActiveOrder(actor: owner, fromTableId: from, toTableId: to);
    final db = await database.database;
    final moved = await db.query('orders', columns: ['table_id'], where: 'id = ?', whereArgs: [order.id]);
    expect(moved.single['table_id'], to);
    await expectLater(tables.transferActiveOrder(actor: owner, fromTableId: from, toTableId: to),
      throwsA(isA<StateError>()));
  });


  test('server assignment and table merge/split are persisted safely', () async {
    final serverId = await auth.createStaff(actor: owner, displayName: 'Server One', pin: '5678', role: 'server');
    final first = await tables.saveTable(actor: owner, name: 'M1', capacity: 4);
    final second = await tables.saveTable(actor: owner, name: 'M2', capacity: 4);
    await tables.assignServer(actor: owner, tableId: first, serverUserId: serverId);
    expect((await tables.getTables(actor: owner, )).firstWhere((row) => row['id'] == first)['assigned_server_user_id'], serverId);
    await tables.mergeTables(actor: owner, primaryTableId: first, tableIds: [first, second]);
    final merged = await tables.getTables(actor: owner, );
    final group = merged.firstWhere((row) => row['id'] == first)['merge_group_id'];
    expect(group, isNotNull);
    expect(merged.firstWhere((row) => row['id'] == second)['merge_group_id'], group);
    await tables.splitTableGroup(actor: owner, tableId: second);
    final split = await tables.getTables(actor: owner, );
    expect(split.every((row) => row['merge_group_id'] == null), isTrue);
  });

  test('merge rejects tables with active orders or future reservations', () async {
    final first = await tables.saveTable(actor: owner, name: 'Safe-M1', capacity: 4);
    final second = await tables.saveTable(actor: owner, name: 'Safe-M2', capacity: 4);
    await orders.createOrder(actor: owner, idempotencyKey: 'merge-active-order',
      orderType: 'dine_in', tableId: first,
      lines: [OrderLineInput(menuItemId: itemId, quantityMilli: 1000)]);
    await expectLater(tables.mergeTables(actor: owner, primaryTableId: first,
      tableIds: [first, second]), throwsA(isA<StateError>()));
    final db = await database.database;
    await db.update('orders', {'status': 'completed'}, where: 'table_id = ?', whereArgs: [first]);
    await tables.createReservation(actor: owner, idempotencyKey: 'merge-reservation',
      guestName: 'Reserved guest', partySize: 2,
      reservationAt: DateTime.now().add(const Duration(days: 2)), tableId: second);
    await expectLater(tables.mergeTables(actor: owner, primaryTableId: first,
      tableIds: [first, second]), throwsA(isA<StateError>()));
  });

  test('merged seating is treated as one occupied unit and transfers as a group', () async {
    final first = await tables.saveTable(actor: owner, name: 'Group-A', capacity: 4);
    final second = await tables.saveTable(actor: owner, name: 'Group-B', capacity: 4);
    final destination = await tables.saveTable(actor: owner, name: 'Group-C', capacity: 4);
    await tables.mergeTables(actor: owner, primaryTableId: first, tableIds: [first, second]);
    await orders.createOrder(actor: owner, idempotencyKey: 'merged-order-1',
      orderType: 'dine_in', tableId: first,
      lines: [OrderLineInput(menuItemId: itemId, quantityMilli: 1000)]);
    await expectLater(orders.createOrder(actor: owner, idempotencyKey: 'merged-order-2',
      orderType: 'dine_in', tableId: second,
      lines: [OrderLineInput(menuItemId: itemId, quantityMilli: 1000)]),
      throwsA(isA<StateError>()));
    await expectLater(tables.setOperationalStatus(actor: owner, tableId: second, status: 'cleaning'),
      throwsA(isA<StateError>()));
    await expectLater(tables.setTableActive(actor: owner, tableId: second, active: false),
      throwsA(isA<StateError>()));
    expect((await tables.getAvailableTables(actor: owner)).map((row) => row['id']), isNot(contains(second)));
    await tables.transferActiveOrder(actor: owner, fromTableId: second, toTableId: destination);
    final db = await database.database;
    final active = await db.query('orders', columns: ['table_id'], where: "status NOT IN ('completed','cancelled')");
    expect(active.single['table_id'], destination);
    expect((await tables.getAvailableTables(actor: owner)).map((row) => row['id']), contains(first));
    expect((await tables.getAvailableTables(actor: owner)).map((row) => row['id']), contains(second));
  });

  test('reservation cannot be created on a table or merged group with an active order', () async {
    final first = await tables.saveTable(actor: owner, name: 'Occupied-R1', capacity: 4);
    final second = await tables.saveTable(actor: owner, name: 'Occupied-R2', capacity: 4);
    final third = await tables.saveTable(actor: owner, name: 'Free-R3', capacity: 4);
    await tables.mergeTables(actor: owner, primaryTableId: first, tableIds: [first, second]);
    await orders.createOrder(actor: owner, idempotencyKey: 'occupied-reservation-order',
      orderType: 'dine_in', tableId: first,
      lines: [OrderLineInput(menuItemId: itemId, quantityMilli: 1000)]);
    final at = DateTime.now().add(const Duration(hours: 2));

    await expectLater(tables.createReservation(actor: owner,
      idempotencyKey: 'reserve-occupied-primary', guestName: 'Guest', partySize: 2,
      reservationAt: at, tableId: first), throwsA(isA<StateError>()));
    await expectLater(tables.createReservation(actor: owner,
      idempotencyKey: 'reserve-occupied-secondary', guestName: 'Guest', partySize: 2,
      reservationAt: at, tableId: second), throwsA(isA<StateError>()));

    final availableReservation = await tables.createReservation(actor: owner,
      idempotencyKey: 'reserve-free-table', guestName: 'Free Guest', partySize: 2,
      reservationAt: at, tableId: third);
    expect(availableReservation, isNotEmpty);
  });

  test('reservation supports multiple tables and validates combined capacity and conflicts', () async {
    final first = await tables.saveTable(actor: owner, name: 'R-M1', capacity: 4);
    final second = await tables.saveTable(actor: owner, name: 'R-M2', capacity: 4);
    final third = await tables.saveTable(actor: owner, name: 'R-M3', capacity: 2);
    final at = DateTime.now().add(const Duration(hours: 1));
    final reservationId = await tables.createReservation(actor: owner,
      idempotencyKey: 'multi-table-reservation', guestName: 'Large Party', partySize: 7,
      reservationAt: at, tableIds: [first, second]);
    final reservation = (await tables.getReservations(actor: owner, from: at.subtract(const Duration(hours: 1)),
      to: at.add(const Duration(hours: 1)))).single;
    expect(reservation['id'], reservationId);
    expect(reservation['table_ids'], containsAll([first, second]));
    expect(reservation['table_names'], containsAll(['R-M1', 'R-M2']));
    final firstTableRow = (await tables.getTables(actor: owner)).singleWhere((row) => row['id'] == first);
    final secondTableRow = (await tables.getTables(actor: owner)).singleWhere((row) => row['id'] == second);
    expect(firstTableRow['reservation_id'], reservationId);
    expect(secondTableRow['reservation_id'], reservationId);
    await expectLater(tables.createReservation(actor: owner,
      idempotencyKey: 'multi-table-too-small', guestName: 'Too Large', partySize: 9,
      reservationAt: at, tableIds: [first, second]), throwsA(isA<StateError>()));
    await expectLater(tables.createReservation(actor: owner,
      idempotencyKey: 'multi-table-conflict', guestName: 'Conflict', partySize: 2,
      reservationAt: at.add(const Duration(minutes: 30)), tableIds: [second, third]),
      throwsA(isA<StateError>()));
    final separate = await tables.createReservation(actor: owner,
      idempotencyKey: 'multi-table-no-conflict', guestName: 'Separate', partySize: 2,
      reservationAt: at, tableIds: [third]);
    expect(separate, isNot(reservationId));
  });

  test('seated reservation remains attached to its table until completed', () async {
    final id = await tables.saveTable(actor: owner, name: 'Seated-R1', capacity: 4);
    final at = DateTime.now().add(const Duration(hours: 1));
    final reservationId = await tables.createReservation(actor: owner,
      idempotencyKey: 'seated-reservation', guestName: 'Seated guest', partySize: 2,
      reservationAt: at, tableId: id);
    await tables.updateReservationStatus(actor: owner, reservationId: reservationId, status: 'seated');
    final row = (await tables.getTables(actor: owner, )).singleWhere((row) => row['id'] == id);
    expect(row['reservation_status'], 'seated');
    expect(row['reserved_guest'], 'Seated guest');
    await tables.updateReservationStatus(actor: owner, reservationId: reservationId, status: 'completed');
    final completed = (await tables.getTables(actor: owner, )).singleWhere((row) => row['id'] == id);
    expect(completed['reservation_id'], isNull);
  });

  test('server without table management permission cannot create or update reservations', () async {
    final serverId = await auth.createStaff(actor: owner, displayName: 'Server Two', pin: '6789', role: 'server');
    final server = await auth.signIn(displayName: 'Server Two', pin: '6789');
    final at = DateTime.now().add(const Duration(days: 1));
    await expectLater(tables.createReservation(actor: server,
      idempotencyKey: 'server-reservation', guestName: 'Guest', partySize: 2, reservationAt: at),
      throwsA(isA<AuthException>()));
    expect(serverId, isNotEmpty);
  });

  test('seated reservation blocks an overlapping reservation on the same table until completed', () async {
    final id = await tables.saveTable(actor: owner, name: 'Seated-Conflict', capacity: 4);
    final at = DateTime.now().add(const Duration(hours: 2));
    final reservationId = await tables.createReservation(actor: owner,
      idempotencyKey: 'seated-conflict-original', guestName: 'First guest', partySize: 2,
      reservationAt: at, durationMinutes: 90, tableId: id);
    await tables.updateReservationStatus(actor: owner, reservationId: reservationId, status: 'seated');

    await expectLater(tables.createReservation(actor: owner,
      idempotencyKey: 'seated-conflict-overlap', guestName: 'Second guest', partySize: 2,
      reservationAt: at.add(const Duration(minutes: 30)), durationMinutes: 60, tableId: id),
      throwsA(isA<StateError>()));

    await tables.updateReservationStatus(actor: owner, reservationId: reservationId, status: 'completed');
    final nextReservation = await tables.createReservation(actor: owner,
      idempotencyKey: 'seated-conflict-after-completion', guestName: 'Third guest', partySize: 2,
      reservationAt: at.add(const Duration(minutes: 30)), durationMinutes: 60, tableId: id);
    expect(nextReservation, isNot(reservationId));
  });

  test('every table in a multi-table reservation is protected from destructive changes', () async {
    final first = await tables.saveTable(actor: owner, name: 'Protected-R1', capacity: 4);
    final second = await tables.saveTable(actor: owner, name: 'Protected-R2', capacity: 4);
    final third = await tables.saveTable(actor: owner, name: 'Protected-R3', capacity: 4);
    final reservationId = await tables.createReservation(
      actor: owner,
      idempotencyKey: 'protect-secondary-reservation-table',
      guestName: 'Large party',
      partySize: 6,
      reservationAt: DateTime.now().add(const Duration(days: 1)),
      tableIds: [first, second],
    );

    // Secondary assignments live in table_ids_json and must be protected too.
    await expectLater(tables.deleteTable(actor: owner, tableId: second), throwsA(isA<StateError>()));
    await expectLater(tables.setTableActive(actor: owner, tableId: second, active: false), throwsA(isA<StateError>()));
    await expectLater(tables.setOperationalStatus(actor: owner, tableId: second, status: 'cleaning'), throwsA(isA<StateError>()));
    await expectLater(tables.mergeTables(actor: owner, primaryTableId: second, tableIds: [second, third]), throwsA(isA<StateError>()));

    expect((await tables.getTables(actor: owner)).where((row) => row['id'] == second), hasLength(1));
    await tables.updateReservationStatus(actor: owner, reservationId: reservationId, status: 'cancelled');
  });



  test('available tables exclude booked and seated reservations across multi-table assignments', () async {
    final primary = await tables.saveTable(actor: owner, name: 'Avail-R1', capacity: 2);
    final secondary = await tables.saveTable(actor: owner, name: 'Avail-R2', capacity: 2);
    final free = await tables.saveTable(actor: owner, name: 'Avail-R3', capacity: 2);
    await tables.createReservation(
      actor: owner,
      idempotencyKey: 'availability-booked-multi',
      guestName: 'Booked party',
      partySize: 4,
      reservationAt: DateTime.now().add(const Duration(minutes: 30)),
      tableIds: [primary, secondary],
    );

    var availableIds = (await tables.getAvailableTables(actor: owner))
        .map((row) => row['id']).toSet();
    expect(availableIds, isNot(contains(primary)));
    expect(availableIds, isNot(contains(secondary)));
    expect(availableIds, contains(free));

    final reservation = (await tables.getReservations(
      actor: owner,
      from: DateTime.now().subtract(const Duration(minutes: 1)),
      to: DateTime.now().add(const Duration(hours: 2)),
    )).single;
    await tables.updateReservationStatus(
      actor: owner,
      reservationId: reservation['id'] as String,
      status: 'seated',
    );
    availableIds = (await tables.getAvailableTables(actor: owner))
        .map((row) => row['id']).toSet();
    expect(availableIds, isNot(contains(primary)));
    expect(availableIds, isNot(contains(secondary)));

    await tables.updateReservationStatus(
      actor: owner,
      reservationId: reservation['id'] as String,
      status: 'completed',
    );
    availableIds = (await tables.getAvailableTables(actor: owner))
        .map((row) => row['id']).toSet();
    expect(availableIds, containsAll([primary, secondary, free]));
  });

  test('available tables remain listed for reservations outside the next dining window', () async {
    final tableId = await tables.saveTable(actor: owner, name: 'Avail-Future', capacity: 2);
    await tables.createReservation(
      actor: owner,
      idempotencyKey: 'availability-far-future',
      guestName: 'Later party',
      partySize: 2,
      reservationAt: DateTime.now().add(const Duration(hours: 3)),
      tableId: tableId,
    );
    expect(
      (await tables.getAvailableTables(actor: owner)).map((row) => row['id']),
      contains(tableId),
    );
  });

}
