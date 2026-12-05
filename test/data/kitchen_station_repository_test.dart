import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:kushigrand_pos/data/app_database.dart';
import 'package:kushigrand_pos/data/auth_repository.dart';
import 'package:kushigrand_pos/data/kitchen_station_repository.dart';
import 'package:kushigrand_pos/data/menu_repository.dart';

void main() {
  late AppDatabase database;
  late AuthRepository auth;
  late AuthSession owner;
  late KitchenStationRepository stations;
  late String menuItemId;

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
    stations = KitchenStationRepository(database);
    menuItemId = await MenuRepository(database).saveMenuItem(
      actor: owner,
      name: 'Idli',
      sku: 'IDLI-001',
      pricePaise: 3000,
      taxRateBasisPoints: 500,
      isVegetarian: true,
    );
  });

  tearDown(() async => database.close());

  test('creates stations and routes a menu item to an active station', () async {
    final id = await stations.saveStation(actor: owner, name: 'Tandoor', sortOrder: 2);
    await stations.assignMenuItem(actor: owner, menuItemId: menuItemId, stationId: id);

    final station = await stations.getStationForMenuItem(
      actor: owner, menuItemId: menuItemId);
    expect(station?.id, id);
    expect(station?.name, 'Tandoor');
    expect((await stations.getStations(actor: owner, activeOnly: true)).map((s) => s.id), contains(id));

    final events = await (await database.database).query(
      'audit_logs',
      where: 'action = ?',
      whereArgs: ['menu_item_kitchen_station_assigned'],
    );
    expect(events, hasLength(1));
    final syncEvents = await (await database.database).query('sync_queue',
      where: "entity_type IN ('kitchen_station', 'menu_item_kitchen_station')");
    expect(syncEvents.map((event) => event['entity_type']).toSet(),
      {'kitchen_station', 'menu_item_kitchen_station'});
  });

  test('requires kitchen ticket access to read a menu item station route', () async {
    final id = await stations.saveStation(actor: owner, name: 'Grill');
    await stations.assignMenuItem(actor: owner, menuItemId: menuItemId, stationId: id);
    await auth.createStaff(actor: owner, displayName: 'Restricted', pin: '5678', role: 'server');
    final staff = await auth.signIn(displayName: 'Restricted', pin: '5678');
    await auth.updateStaffPermissions(actor: owner, userId: staff.user.id, permissions: {});
    final restricted = await auth.signIn(displayName: 'Restricted', pin: '5678');

    await expectLater(
      stations.getStationForMenuItem(actor: restricted, menuItemId: menuItemId),
      throwsA(isA<AuthException>()),
    );
    expect((await stations.getStationForMenuItem(
      actor: owner, menuItemId: menuItemId))?.id, id);
  });

  test('rejects duplicate station names regardless of case', () async {
    await stations.saveStation(actor: owner, name: 'Grill');
    await expectLater(
      stations.saveStation(actor: owner, name: 'grill'),
      throwsA(isA<ArgumentError>()),
    );
  });

  test('prevents deactivation while menu items are assigned', () async {
    final id = await stations.saveStation(actor: owner, name: 'Desserts');
    await stations.assignMenuItem(actor: owner, menuItemId: menuItemId, stationId: id);

    await expectLater(
      stations.saveStation(actor: owner, id: id, name: 'Desserts', isActive: false),
      throwsA(isA<StateError>()),
    );
    expect((await stations.getStations(actor: owner, activeOnly: true)).any((s) => s.id == id), isTrue);
  });

  test('staff need explicit kitchen station management permission', () async {
    await auth.createStaff(
      actor: owner,
      displayName: 'Cashier',
      pin: '5678',
      role: 'cashier',
    );
    final cashier = await auth.signIn(displayName: 'Cashier', pin: '5678');

    await expectLater(
      stations.saveStation(actor: cashier, name: 'Grill'),
      throwsA(isA<AuthException>()),
    );

    await auth.updateStaffPermissions(
      actor: owner,
      userId: cashier.user.id,
      permissions: {PosPermission.manageKitchenStations},
    );
    final authorizedCashier = await auth.signIn(displayName: 'Cashier', pin: '5678');
    final id = await stations.saveStation(actor: authorizedCashier, name: 'Grill');
    expect(id, isNotEmpty);
  });
}
