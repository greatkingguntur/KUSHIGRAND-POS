import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:crypto/crypto.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:kushigrand_pos/data/app_database.dart';
import 'package:kushigrand_pos/data/restaurant_profile_repository.dart';
import 'package:kushigrand_pos/data/auth_repository.dart';
import 'package:kushigrand_pos/data/device_repository.dart';
import 'package:kushigrand_pos/data/ingredient_repository.dart';
import 'package:kushigrand_pos/data/hotel_workspace_repository.dart';
import 'package:kushigrand_pos/data/kitchen_station_repository.dart';
import 'package:kushigrand_pos/data/order_repository.dart';
import 'package:kushigrand_pos/data/menu_repository.dart';
import 'package:kushigrand_pos/data/sync_inbox_repository.dart';
import 'package:kushigrand_pos/data/sync_queue_repository.dart';
import 'package:kushigrand_pos/data/sync_inbox_processor.dart';
import 'package:kushigrand_pos/services/lan_sync_transport.dart';
import 'package:kushigrand_pos/services/master_tls_identity.dart';

void main() {
  group('trusted LAN address policy', () {
    test('allows loopback for local-only diagnostics and tests', () {
      expect(isTrustedLanAddress(InternetAddress('127.0.0.1')), isTrue);
      expect(isTrustedLanAddress(InternetAddress('::1')), isTrue);
    });

    test('allows RFC1918 private IPv4 ranges', () {
      for (final address in [
        '10.2.3.4',
        '172.16.0.1',
        '172.31.255.254',
        '192.168.1.20',
      ]) {
        expect(isTrustedLanAddress(InternetAddress(address)), isTrue,
            reason: '$address should be accepted as a private LAN address');
      }
    });

    test('allows IPv6 unique-local addresses', () {
      expect(isTrustedLanAddress(InternetAddress('fc00::10')), isTrue);
      expect(isTrustedLanAddress(InternetAddress('fd12:3456::10')), isTrue);
    });

    test('rejects public, link-local and unspecified addresses', () {
      for (final address in [
        '8.8.8.8',
        '1.1.1.1',
        '169.254.1.2',
        '0.0.0.0',
        '2001:4860:4860::8888',
        'fe80::1',
        '::',
      ]) {
        expect(isTrustedLanAddress(InternetAddress(address)), isFalse,
            reason: '$address must not access the master sync listener');
      }
    });
  });
  late Directory databaseDirectory;
  late AppDatabase masterDb;
  late AppDatabase terminalDb;
  late SyncInboxRepository inbox;
  late SyncQueueRepository queue;
  late String deviceId;
  late String token;
  LanSyncServer? server;
  late Uri masterUri;
  late String certificateFingerprint;

  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  setUp(() async {
    // Use distinct on-disk databases: the master and terminal must never share
    // the same SQLite file, even in tests.
    databaseDirectory = await Directory.systemTemp.createTemp('lan_sync_test_');
    masterDb = AppDatabase(
      databasePath: '${databaseDirectory.path}/master.db',
    );
    terminalDb = AppDatabase(
      databasePath: '${databaseDirectory.path}/terminal.db',
    );
    await masterDb.database;
    await terminalDb.database;
    final masterAuth = AuthRepository(masterDb);
    await masterAuth.bootstrapOwner(displayName: 'Owner', pin: '1234');
    final owner = await masterAuth.signIn(displayName: 'Owner', pin: '1234');
    final paired = await DeviceRepository(masterDb).registerTerminal(
      actor: owner, deviceName: 'Counter 1');
    deviceId = paired.deviceId;
    token = paired.pairingToken;
    inbox = SyncInboxRepository(masterDb);
    queue = SyncQueueRepository(terminalDb);
    final terminalAuth = AuthRepository(terminalDb);
    await terminalAuth.bootstrapOwner(displayName: 'Terminal owner', pin: '5678');
    final terminalOwner = await terminalAuth.signIn(
      displayName: 'Terminal owner', pin: '5678');
    await RestaurantProfileRepository(terminalDb).saveProfile(
      actor: terminalOwner,
      restaurantName: 'KushiGrand',
      businessType: 'full_service',
      taxMode: 'exclusive',
      gstin: '29ABCDE1234F1Z5',
      gstTreatment: 'restaurant_5',
      gstSupplyType: 'intra_state',
      enabledOrderTypes: RestaurantProfileRepository.orderTypes.keys.toSet(),
      enabledModules: RestaurantProfileRepository.modules.keys.toSet(),
    );
    final itemId = await MenuRepository(terminalDb).saveMenuItem(
      actor: terminalOwner, name: 'Tea', pricePaise: 10000,
      taxRateBasisPoints: 500, isVegetarian: true);
    await OrderRepository(terminalDb).createOrder(
      actor: terminalOwner, idempotencyKey: 'lan-test-order',
      orderType: 'takeaway',
      lines: [OrderLineInput(menuItemId: itemId, quantityMilli: 1000)]);
    // This suite exercises the LAN order transport, not catalogue snapshot
    // delivery. PR4 now queues the menu/profile writes above as separate
    // catalogue events, so keep the single order event as the fixture payload.
    final terminalHandle = await terminalDb.database;
    await terminalHandle.delete('sync_queue', where: 'entity_type <> ?', whereArgs: ['order']);
    final tlsIdentity = await MasterTlsIdentity.generateEphemeral();
    certificateFingerprint = tlsIdentity.fingerprint;
    server = LanSyncServer(inbox, tlsIdentity: tlsIdentity,
      processor: SyncInboxProcessor(masterDb),
      authRepository: AuthRepository(masterDb));
    masterUri = await server!.start(
      bindAddress: InternetAddress.loopbackIPv4, port: 0);
  });

  tearDown(() async {
    await server?.stop();
    await masterDb.close();
    await terminalDb.close();
    await databaseDirectory.delete(recursive: true);
  });

  test('rejects oversized chunked event bodies without a Content-Length header', () async {
    final client = HttpClient(
      context: SecurityContext(withTrustedRoots: false),
    )..badCertificateCallback = (certificate, host, port) =>
        sha256.convert(certificate.der).toString() == certificateFingerprint;
    final request = await client.postUrl(masterUri.resolve('/v1/events'));
    request.headers.set('x-device-id', deviceId);
    request.headers.set(HttpHeaders.authorizationHeader, 'Bearer $token');
    request.headers.contentType = ContentType.json;
    // HttpClientRequest uses chunked transfer encoding when contentLength is -1.
    request.contentLength = -1;
    request.write(' ' * (1024 * 1024 + 1));
    final response = await request.close();
    final responseBody = await utf8.decoder.bind(response).join();
    expect(response.statusCode, HttpStatus.badRequest);
    expect(responseBody, contains('Request exceeds 1 MiB.'));
    client.close(force: true);
  });

  test('paired terminal authenticates staff against Master POS and respects deactivation', () async {
    final masterAuth = AuthRepository(masterDb);
    final owner = await masterAuth.signIn(displayName: 'Owner', pin: '1234');
    final staffId = await masterAuth.createStaff(
      actor: owner,
      displayName: 'Remote Cashier',
      pin: '4321',
      role: 'cashier',
    );
    final client = LanSyncClient(
      masterUri: masterUri,
      deviceId: deviceId,
      pairingToken: token,
      certificateFingerprint: certificateFingerprint,
    );
    final session = await client.authenticateStaff(
      displayName: 'Remote Cashier',
      pin: '4321',
    );
    expect(session.user.id, staffId);
    expect(session.user.role, 'cashier');
    expect(session.can(PosPermission.collectPayments), isTrue);
    expect(session.can(PosPermission.viewBillAmounts), isTrue);

    await masterAuth.setStaffActive(
      actor: owner,
      userId: staffId,
      active: false,
    );
    await expectLater(
      client.authenticateStaff(displayName: 'Remote Cashier', pin: '4321'),
      throwsA(isA<AuthException>()),
    );
    client.close(force: true);
  });

  test('paired terminal receives the master menu catalogue and preserves local stock', () async {
    final masterAuth = AuthRepository(masterDb);
    final masterOwner = await masterAuth.signIn(displayName: 'Owner', pin: '1234');
    final terminalAuth = AuthRepository(terminalDb);
    final terminalOwner = await terminalAuth.signIn(
      displayName: 'Terminal owner', pin: '5678');

    final masterMenu = MenuRepository(masterDb);
    final terminalMenu = MenuRepository(terminalDb);
    final categoryId = await masterMenu.saveCategory(
      actor: masterOwner, name: 'Main Course', sortOrder: 2);
    await masterMenu.saveMenuItem(
      actor: masterOwner, categoryId: categoryId, name: 'Paneer Tikka',
      sku: 'PANEER-001', pricePaise: 24500, taxRateBasisPoints: 500,
      isVegetarian: true);
    final localItemId = await terminalMenu.saveMenuItem(
      actor: terminalOwner, name: 'Old Paneer Name', sku: 'PANEER-001',
      pricePaise: 20000, taxRateBasisPoints: 500, isVegetarian: true);
    final terminalDbHandle = await terminalDb.database;
    await terminalDbHandle.update('menu_items', {'stock_quantity_milli': 7000},
      where: 'id = ?', whereArgs: [localItemId]);

    final client = LanSyncClient(masterUri: masterUri, deviceId: deviceId,
      pairingToken: token, certificateFingerprint: certificateFingerprint);
    try {
      await client.syncMenuCatalogueSnapshot(database: terminalDb);
      final synced = (await terminalDbHandle.query('menu_items',
        where: 'sku = ?', whereArgs: ['PANEER-001'])).single;
      expect(synced['id'], localItemId);
      expect(synced['name'], 'Paneer Tikka');
      expect(synced['price_paise'], 24500);
      expect(synced['category_id'], categoryId);
      expect(synced['stock_quantity_milli'], 7000);
      expect((await terminalDbHandle.query('categories',
        where: 'id = ?', whereArgs: [categoryId])).single['name'], 'Main Course');

      final retired = (await terminalDbHandle.query('menu_items',
        where: 'name = ?', whereArgs: ['Tea'])).single;
      expect(retired['is_available'], 0);
    } finally {
      client.close(force: true);
    }
  });

  test('menu catalogue endpoint rejects an unpaired terminal', () async {
    final client = LanSyncClient(masterUri: masterUri, deviceId: deviceId,
      pairingToken: 'invalid-token', certificateFingerprint: certificateFingerprint);
    try {
      await expectLater(
        client.syncMenuCatalogueSnapshot(database: terminalDb),
        throwsA(isA<HttpException>()),
      );
    } finally {
      client.close(force: true);
    }
  });

  test('health endpoint confirms protocol compatibility', () async {
    final client = LanSyncClient(masterUri: masterUri,
      deviceId: deviceId, pairingToken: token, certificateFingerprint: certificateFingerprint);
    expect(await client.checkMaster(), isTrue);
    client.close(force: true);
  });

  test('wrong certificate fingerprint is rejected', () async {
    final client = LanSyncClient(masterUri: masterUri, deviceId: deviceId,
      pairingToken: token, certificateFingerprint: List.filled(64, '0').join());
    expect(client.checkMaster(), throwsA(anything));
    client.close(force: true);
  });

  test('HTTP downgrade is rejected before making a request', () {
    expect(() => LanSyncClient(
      masterUri: masterUri.replace(scheme: 'http'),
      deviceId: deviceId,
      pairingToken: token,
      certificateFingerprint: certificateFingerprint,
    ), throwsArgumentError);
  });

  test('pairing endpoint validates active terminal credentials', () async {
    final client = LanSyncClient(masterUri: masterUri,
      deviceId: deviceId, pairingToken: token, certificateFingerprint: certificateFingerprint);
    expect(await client.validateCredentials(), isTrue);
    client.close(force: true);
  });

  test('pairing endpoint rejects an invalid token and unknown device', () async {
    final invalidTokenClient = LanSyncClient(masterUri: masterUri,
      deviceId: deviceId, pairingToken: 'invalid-token', certificateFingerprint: certificateFingerprint);
    expect(await invalidTokenClient.validateCredentials(), isFalse);
    invalidTokenClient.close(force: true);

    final unknownDeviceClient = LanSyncClient(masterUri: masterUri,
      deviceId: '0123456789abcdef0123456789abcdef', pairingToken: token,
      certificateFingerprint: certificateFingerprint);
    expect(await unknownDeviceClient.validateCredentials(), isFalse);
    unknownDeviceClient.close(force: true);
  });

  test('ingredient recipe snapshot reconciles changed and removed recipes without overwriting local stock', () async {
    final masterAuth = AuthRepository(masterDb);
    final masterOwner = await masterAuth.signIn(displayName: 'Owner', pin: '1234');
    final terminalAuth = AuthRepository(terminalDb);
    final terminalOwner = await terminalAuth.signIn(
      displayName: 'Terminal owner', pin: '5678');

    final masterMenu = MenuRepository(masterDb);
    final terminalMenu = MenuRepository(terminalDb);
    final masterItem = await masterMenu.saveMenuItem(
      actor: masterOwner, name: 'Paneer Tikka', sku: 'PANEER-001',
      pricePaise: 20000, taxRateBasisPoints: 500, isVegetarian: true);
    final terminalItem = await terminalMenu.saveMenuItem(
      actor: terminalOwner, name: 'Paneer Tikka', sku: 'PANEER-001',
      pricePaise: 20000, taxRateBasisPoints: 500, isVegetarian: true);
    await masterMenu.saveMenuItem(
      actor: masterOwner, name: 'Old Tea', sku: 'TEA-OLD',
      pricePaise: 10000, taxRateBasisPoints: 500, isVegetarian: true);
    final terminalLegacyItem = await terminalMenu.saveMenuItem(
      actor: terminalOwner, name: 'Old Tea', sku: 'TEA-OLD',
      pricePaise: 10000, taxRateBasisPoints: 500, isVegetarian: true);

    final masterIngredients = IngredientRepository(masterDb);
    final terminalIngredients = IngredientRepository(terminalDb);
    final flourId = await masterIngredients.saveIngredient(
      actor: masterOwner, name: 'Flour', unitCode: 'g',
      openingStockMilli: 10000, lowStockThresholdMilli: 1000);
    final terminalDbHandle = await terminalDb.database;
    final now = DateTime.now().toUtc().millisecondsSinceEpoch;
    await terminalDbHandle.insert('ingredients', {
      'id': flourId, 'name': 'Flour', 'unit_code': 'g',
      'stock_quantity_milli': 7777, 'low_stock_threshold_milli': 1000,
      'is_active': 1, 'created_at_utc_ms': now, 'updated_at_utc_ms': now,
    });
    await masterIngredients.saveRecipe(
      actor: masterOwner, menuItemId: masterItem,
      components: [RecipeComponentInput(
        ingredientId: flourId, quantityPerMenuUnitMilli: 2500)]);
    await terminalIngredients.saveRecipe(
      actor: terminalOwner, menuItemId: terminalLegacyItem,
      components: [RecipeComponentInput(
        ingredientId: flourId, quantityPerMenuUnitMilli: 9000)]);

    final client = LanSyncClient(masterUri: masterUri,
      deviceId: deviceId, pairingToken: token,
      certificateFingerprint: certificateFingerprint);
    await client.syncIngredientRecipeSnapshot(database: terminalDb);

    final flour = (await terminalDbHandle.query('ingredients',
      where: 'id = ?', whereArgs: [flourId])).single;
    expect(flour['stock_quantity_milli'], 7777,
      reason: 'A catalogue pull must not overwrite terminal-local stock.');
    expect(await terminalIngredients.getRecipe(terminalItem, actor: terminalOwner), hasLength(1));
    expect((await terminalIngredients.getRecipe(terminalItem, actor: terminalOwner)).single[
      'quantity_per_menu_unit_milli'], 2500);
    expect(await terminalIngredients.getRecipe(terminalLegacyItem, actor: terminalOwner), isEmpty,
      reason: 'A recipe removed on the master must be removed on the terminal.');
    client.close(force: true);
  });

  test('master kitchen station routes synchronize to terminals by shared SKU', () async {
    final masterAuth = AuthRepository(masterDb);
    final masterOwner = await masterAuth.signIn(displayName: 'Owner', pin: '1234');
    final terminalAuth = AuthRepository(terminalDb);
    final terminalOwner = await terminalAuth.signIn(
      displayName: 'Terminal owner', pin: '5678');
    final masterItem = await MenuRepository(masterDb).saveMenuItem(
      actor: masterOwner, name: 'Coffee', sku: 'COFFEE-001',
      pricePaise: 15000, taxRateBasisPoints: 500, isVegetarian: true);
    final terminalItem = await MenuRepository(terminalDb).saveMenuItem(
      actor: terminalOwner, name: 'Coffee', sku: 'COFFEE-001',
      pricePaise: 15000, taxRateBasisPoints: 500, isVegetarian: true);
    final stationId = await KitchenStationRepository(masterDb).saveStation(
      actor: masterOwner, name: 'Beverages', sortOrder: 1);
    await KitchenStationRepository(masterDb).assignMenuItem(
      actor: masterOwner, menuItemId: masterItem, stationId: stationId);

    final client = LanSyncClient(masterUri: masterUri, deviceId: deviceId,
      pairingToken: token, certificateFingerprint: certificateFingerprint);
    await client.syncKitchenStationSnapshot(database: terminalDb);

    final terminalDbHandle = await terminalDb.database;
    final route = (await terminalDbHandle.query('menu_item_kitchen_stations',
      where: 'menu_item_id = ?', whereArgs: [terminalItem])).single;
    expect(route['station_id'], stationId);
    expect((await terminalDbHandle.query('kitchen_stations',
      where: 'id = ?', whereArgs: [stationId])).single['name'], 'Beverages');
    client.close(force: true);
  });

  test('transfers outbox event and acknowledges only after inbox receipt', () async {
    final client = LanSyncClient(masterUri: masterUri,
      deviceId: deviceId, pairingToken: token, certificateFingerprint: certificateFingerprint);
    final result = await client.syncPending(queue: queue);
    expect(result, {'sent': 1, 'duplicates': 0, 'failed': 0});
    expect((await queue.getStats())['synced'], 1);
    expect(await inbox.getReceived(), isEmpty);
    expect((await inbox.getStats())['processed'], 1);
    expect(await (await masterDb.database).query('orders'), hasLength(1));
    client.close(force: true);
  });

  test('offline outbox survives terminal restart and reconnects to a restarted master', () async {
    final terminalPath = '${databaseDirectory.path}/terminal.db';
    await server!.stop();
    server = null;

    // Simulate the Android process/database handle closing while the master is
    // unavailable. The durable outbox must survive reopening the same file.
    await terminalDb.close();
    terminalDb = AppDatabase(databasePath: terminalPath);
    queue = SyncQueueRepository(terminalDb);
    expect((await queue.getStats())['pending'], 1);

    final tlsIdentity = await MasterTlsIdentity.generateEphemeral();
    certificateFingerprint = tlsIdentity.fingerprint;
    server = LanSyncServer(inbox, tlsIdentity: tlsIdentity,
      processor: SyncInboxProcessor(masterDb));
    masterUri = await server!.start(
      bindAddress: InternetAddress.loopbackIPv4, port: 0);

    final client = LanSyncClient(masterUri: masterUri,
      deviceId: deviceId, pairingToken: token,
      certificateFingerprint: certificateFingerprint);
    final result = await client.syncPending(queue: queue);
    expect(result, {'sent': 1, 'duplicates': 0, 'failed': 0});
    expect((await queue.getStats())['pending'], 0);
    expect((await queue.getStats())['synced'], 1);
    expect((await inbox.getStats())['processed'], 1);
    expect(await (await masterDb.database).query('orders'), hasLength(1));
    client.close(force: true);
  });

  test('master processes a received order into orders, items and kitchen ticket', () async {
    final client = LanSyncClient(masterUri: masterUri,
      deviceId: deviceId, pairingToken: token, certificateFingerprint: certificateFingerprint);
    final delivery = await client.syncPending(queue: queue);
    expect(delivery['sent'], 1);

    expect((await inbox.getStats())['processed'], 1);

    final db = await masterDb.database;
    final orders = await db.query('orders');
    final items = await db.query('order_items');
    final tickets = await db.query('kot_tickets');
    final kotItems = await db.query('kot_items');
    expect(orders, hasLength(1));
    expect(orders.single['total_paise'], 10500);
    expect(orders.single['device_id'], deviceId);
    expect(items, hasLength(1));
    expect(items.single['item_name_snapshot'], 'Tea');
    expect(tickets, hasLength(1));
    expect(kotItems, hasLength(1));
    expect((await inbox.getStats())['processed'], 1);

    // Replayed transport events must not create a second order or KOT.
    final replay = await client.syncPending(queue: queue);
    expect(replay['sent'], 0);
    expect(await db.query('orders'), hasLength(1));
    expect(await db.query('kot_tickets'), hasLength(1));
    client.close(force: true);
  });

  test('terminal delivers station routing and master creates one KOT per kitchen station', () async {
    final masterAuth = AuthRepository(masterDb);
    final masterOwner = await masterAuth.signIn(displayName: 'Owner', pin: '1234');
    final masterMenu = MenuRepository(masterDb);
    await masterMenu.saveMenuItem(actor: masterOwner, name: 'Tea',
      sku: 'KOT-TEA-001', pricePaise: 1000,
      taxRateBasisPoints: 0, isVegetarian: true);
    await masterMenu.saveMenuItem(actor: masterOwner, name: 'Dosa',
      sku: 'KOT-DOSA-001', pricePaise: 2000,
      taxRateBasisPoints: 0, isVegetarian: true);
    final terminalAuth = AuthRepository(terminalDb);
    final terminalOwner = await terminalAuth.signIn(
      displayName: 'Terminal owner', pin: '5678');
    final menu = MenuRepository(terminalDb);
    final teaId = await menu.saveMenuItem(actor: terminalOwner,
      name: 'Tea', sku: 'KOT-TEA-001', pricePaise: 1000,
      taxRateBasisPoints: 0, isVegetarian: true);
    final dosaId = await menu.saveMenuItem(actor: terminalOwner,
      name: 'Dosa', sku: 'KOT-DOSA-001', pricePaise: 2000,
      taxRateBasisPoints: 0, isVegetarian: true);
    final stationId = await KitchenStationRepository(terminalDb).saveStation(
      actor: terminalOwner, name: 'Drinks', sortOrder: 1);
    await KitchenStationRepository(terminalDb).assignMenuItem(
      actor: terminalOwner, menuItemId: teaId, stationId: stationId);
    final order = await OrderRepository(terminalDb).createOrder(
      actor: terminalOwner, idempotencyKey: 'lan-multi-station-kot',
      orderType: 'takeaway', lines: [
        OrderLineInput(menuItemId: teaId, quantityMilli: 1000),
        OrderLineInput(menuItemId: dosaId, quantityMilli: 1000),
      ]);

    final client = LanSyncClient(masterUri: masterUri, deviceId: deviceId,
      pairingToken: token, certificateFingerprint: certificateFingerprint);
    final delivery = await client.syncPending(queue: queue);
    expect(delivery['failed'], 0);

    final master = await masterDb.database;
    final tickets = await master.query('kot_tickets',
      where: 'order_id = ?', whereArgs: [order.id]);
    expect(tickets, hasLength(2));
    expect(tickets.map((ticket) => ticket['station_id']).toSet(),
      containsAll([stationId, 'default-kitchen']));
    expect(await master.query('kot_ticket_events',
      where: "event_type = 'fired' AND kot_ticket_id IN (SELECT id FROM kot_tickets WHERE order_id = ?)",
      whereArgs: [order.id]), hasLength(2));

    final terminal = await terminalDb.database;
    final teaKot = (await terminal.rawQuery('''
      SELECT ki.id FROM kot_items ki
      JOIN kot_tickets kt ON kt.id = ki.kot_ticket_id
      JOIN order_items oi ON oi.id = ki.order_item_id
      WHERE kt.order_id = ? AND kt.station_id = ? AND oi.menu_item_id = ?
    ''', [order.id, stationId, teaId])).single;
    await OrderRepository(terminalDb).updateKitchenItemStatus(
      actor: terminalOwner, kotItemId: teaKot['id'] as String, status: 'preparing');
    final statusDelivery = await client.syncPending(queue: queue);
    expect(statusDelivery['failed'], 0);
    final masterTea = (await master.rawQuery('''
      SELECT ki.status FROM kot_items ki
      JOIN kot_tickets kt ON kt.id = ki.kot_ticket_id
      JOIN order_items oi ON oi.id = ki.order_item_id
      WHERE kt.order_id = ? AND kt.station_id = ? AND oi.sku_snapshot = ?
    ''', [order.id, stationId, 'KOT-TEA-001'])).single;
    expect(masterTea['status'], 'preparing');
    client.close(force: true);
  });

  test('LAN transport delivers KOT modification and cancellation events in order', () async {
    final client = LanSyncClient(masterUri: masterUri, deviceId: deviceId,
      pairingToken: token, certificateFingerprint: certificateFingerprint);
    final initialDelivery = await client.syncPending(queue: queue);
    expect(initialDelivery['failed'], 0);

    final terminalAuth = AuthRepository(terminalDb);
    final terminalOwner = await terminalAuth.signIn(
      displayName: 'Terminal owner', pin: '5678');
    final terminal = await terminalDb.database;
    final terminalItem = (await terminal.query('kot_items',
      columns: ['id'], limit: 1)).single['id'] as String;

    await OrderRepository(terminalDb).modifyKitchenItem(
      actor: terminalOwner,
      kotItemId: terminalItem,
      quantityMilli: 2000,
      kitchenNote: 'No onion',
      reason: 'Customer requested a quantity and preparation change',
    );
    final modificationDelivery = await client.syncPending(queue: queue);
    expect(modificationDelivery['failed'], 0);

    await OrderRepository(terminalDb).cancelKitchenItem(
      actor: terminalOwner,
      kotItemId: terminalItem,
      reason: 'Customer cancelled before preparation',
    );
    final cancellationDelivery = await client.syncPending(queue: queue);
    expect(cancellationDelivery['failed'], 0);

    final master = await masterDb.database;
    final masterItem = (await master.query('kot_items',
      columns: ['id', 'status'], limit: 1)).single;
    expect(masterItem['status'], 'cancelled');
    final events = await master.query('kot_ticket_events',
      where: 'kot_item_id = ?',
      whereArgs: [masterItem['id']],
      orderBy: 'created_at_utc_ms ASC, id ASC');
    expect(events.map((event) => event['event_type']),
      containsAllInOrder(['item_modified', 'item_cancelled']));
    expect(events.first['reason'],
      'Customer requested a quantity and preparation change');
    expect(events.last['reason'], 'Customer cancelled before preparation');
    client.close(force: true);
  });

  test('master applies terminal payments idempotently and updates order balance', () async {
    final client = LanSyncClient(masterUri: masterUri,
      deviceId: deviceId, pairingToken: token, certificateFingerprint: certificateFingerprint);
    final terminalOrders = await (await terminalDb.database).query('orders');
    final orderId = terminalOrders.single['id'] as String;
    final firstDelivery = await client.syncPending(queue: queue);
    expect(firstDelivery['sent'], 1);
    expect((await inbox.getStats())['processed'], 1);

    final terminalAuth = AuthRepository(terminalDb);
    final terminalOwner = await terminalAuth.signIn(
      displayName: 'Terminal owner', pin: '5678');
    await OrderRepository(terminalDb).recordPayment(
      actor: terminalOwner, orderId: orderId, idempotencyKey: 'lan-test-payment',
      method: 'upi', amountPaise: 10500, referenceNumber: 'UPI-REF-1');
    final paymentDelivery = await client.syncPending(queue: queue);
    expect(paymentDelivery['sent'], 1);
    expect((await inbox.getStats())['processed'], 2);

    final db = await masterDb.database;
    final payments = await db.query('payments');
    final masterOrder = (await db.query('orders',
      where: 'id = ?', whereArgs: [orderId])).single;
    expect(payments, hasLength(1));
    expect(payments.single['amount_paise'], 10500);
    expect(payments.single['payment_method'], 'upi');
    expect(payments.single['reference_number'], 'UPI-REF-1');
    expect(payments.single['device_id'], deviceId);
    expect(masterOrder['payment_status'], 'paid');
    expect((await db.query('audit_logs',
      where: 'action = ?', whereArgs: ['terminal_payment_synced'])), hasLength(1));

    expect(await db.query('payments'), hasLength(1));
    client.close(force: true);
  });

  test('two terminals deliver concurrently with identical local idempotency keys', () async {
    final masterAuth = AuthRepository(masterDb);
    final owner = await masterAuth.signIn(displayName: 'Owner', pin: '1234');
    final secondPairing = await DeviceRepository(masterDb).registerTerminal(
      actor: owner, deviceName: 'Counter 2');

    final secondDb = AppDatabase(
      databasePath: '${databaseDirectory.path}/terminal-2.db');
    await secondDb.database;
    final secondAuth = AuthRepository(secondDb);
    await secondAuth.bootstrapOwner(displayName: 'Terminal 2 owner', pin: '7890');
    final secondOwner = await secondAuth.signIn(
      displayName: 'Terminal 2 owner', pin: '7890');
    final secondItemId = await MenuRepository(secondDb).saveMenuItem(
      actor: secondOwner, name: 'Tea', pricePaise: 10000,
      taxRateBasisPoints: 500, isVegetarian: true);
    await OrderRepository(secondDb).createOrder(
      actor: secondOwner,
      idempotencyKey: 'lan-test-order',
      orderType: 'takeaway',
      lines: [OrderLineInput(menuItemId: secondItemId, quantityMilli: 1000)],
    );

    final firstClient = LanSyncClient(masterUri: masterUri,
      deviceId: deviceId, pairingToken: token, certificateFingerprint: certificateFingerprint);
    final secondQueue = SyncQueueRepository(secondDb);
    final secondClient = LanSyncClient(masterUri: masterUri,
      deviceId: secondPairing.deviceId,
      pairingToken: secondPairing.pairingToken,
      certificateFingerprint: certificateFingerprint);

    try {
      final deliveries = await Future.wait([
        firstClient.syncPending(queue: queue),
        secondClient.syncPending(queue: secondQueue),
      ]);
      expect(deliveries[0], {'sent': 1, 'duplicates': 0, 'failed': 0});
      expect(deliveries[1], {'sent': 1, 'duplicates': 0, 'failed': 0});
      expect((await queue.getStats())['synced'], 1);
      expect((await secondQueue.getStats())['synced'], 1);

      final orders = await (await masterDb.database).query(
        'orders', orderBy: 'device_id');
      expect(orders, hasLength(2));
      expect(orders.map((row) => row['device_id']).toSet(),
        {deviceId, secondPairing.deviceId});
      expect((await inbox.getStats())['processed'], 2);
    } finally {
      firstClient.close(force: true);
      secondClient.close(force: true);
      await secondDb.close();
    }
  });

  test('master rejects unsupported inbox events without applying them', () async {
    await inbox.receive(
      sourceDeviceId: deviceId,
      pairingToken: token,
      entityType: 'menu_item',
      entityId: 'menu-1',
      operation: 'upsert',
      idempotencyKey: 'unsupported-menu-event',
      payload: {'id': 'menu-1'},
    );
    final rejected = await SyncInboxProcessor(masterDb).processReceived();
    expect(rejected.rejected, 1);
    expect((await inbox.getStats())['rejected'], 1);
    expect(await (await masterDb.database).query('orders'), isEmpty);
  });

  test('unsupported event is explicitly rejected and permanently failed at sender', () async {
    final client = LanSyncClient(masterUri: masterUri,
      deviceId: deviceId, pairingToken: token, certificateFingerprint: certificateFingerprint);
    // Replace the fixture outbox with a validly formed but unsupported event.
    final db = await terminalDb.database;
    await db.delete('sync_queue');
    final now = DateTime.now().toUtc().millisecondsSinceEpoch;
    await db.insert('sync_queue', {
      'id': 'unsupported-event-row',
      'entity_type': 'unsupported_entity',
      'entity_id': 'menu-unknown',
      'operation': 'upsert',
      'payload_json': '{"id":"menu-unknown"}',
      'idempotency_key': 'unsupported-menu-event',
      'status': 'pending',
      'attempt_count': 0,
      'created_at_utc_ms': now,
      'updated_at_utc_ms': now,
    });

    final result = await client.syncPending(queue: queue);
    expect(result, {'sent': 0, 'duplicates': 0, 'failed': 1});
    expect((await queue.getStats())['failed'], 1);
    expect((await queue.getStats())['pending'], 0);
    final inboxStatus = await inbox.getEventStatus(sourceDeviceId: deviceId, idempotencyKey: 'unsupported-menu-event');
    expect(inboxStatus?['status'], 'rejected');
    expect(inboxStatus?['last_error'], contains('Unsupported sync event type'));
    client.close(force: true);
  });

  test('invalid pairing credential leaves event unacknowledged for retry', () async {
    final client = LanSyncClient(masterUri: masterUri,
      deviceId: deviceId, pairingToken: 'invalid-token', certificateFingerprint: certificateFingerprint);
    final result = await client.syncPending(queue: queue);
    expect(result['sent'], 0);
    expect(result['failed'], 1);
    expect((await queue.getStats())['pending'], 1);
    expect(await inbox.getReceived(), isEmpty);
    client.close(force: true);
  });

  test('hotel Android outbox traverses paired LAN transport and applies dependency-ordered snapshots once', () async {
    const hotelId = 'b1111111-1111-4111-8111-111111111111';
    const buildingId = 'b2222222-2222-4222-8222-222222222222';
    const floorId = 'b3333333-3333-4333-8333-333333333333';
    const roomTypeId = 'b4444444-4444-4444-8444-444444444444';
    const roomId = 'b5555555-5555-4555-8555-555555555555';

    final hotels = HotelWorkspaceRepository(terminalDb);
    await hotels.saveMany(writes: [
      (
        entityType: 'hotel_property',
        entityId: hotelId,
        hotelId: hotelId,
        payload: {'restaurant_id': 'restaurant-lan-hotel', 'display_name': 'LAN Hotel'},
      ),
      (
        entityType: 'hotel_building',
        entityId: buildingId,
        hotelId: hotelId,
        payload: {'name': 'Main Building', 'code': 'MAIN'},
      ),
      (
        entityType: 'hotel_floor',
        entityId: floorId,
        hotelId: hotelId,
        payload: {'building_id': buildingId, 'name': 'Ground', 'floor_number': 0},
      ),
      (
        entityType: 'hotel_room_type',
        entityId: roomTypeId,
        hotelId: hotelId,
        payload: {'name': 'Standard', 'code': 'STD'},
      ),
      (
        entityType: 'hotel_room',
        entityId: roomId,
        hotelId: hotelId,
        payload: {
          'room_number': '101',
          'building_id': buildingId,
          'floor_id': floorId,
          'room_type_id': roomTypeId,
          'operational_status': 'available',
        },
      ),
    ]);

    // Simulate an Android process restart while the master is unavailable.
    // Both the hotel snapshots and their outbox receipts must survive SQLite reopen.
    await terminalDb.close();
    terminalDb = AppDatabase(databasePath: '${databaseDirectory.path}/terminal.db');
    queue = SyncQueueRepository(terminalDb);

    final client = LanSyncClient(
      masterUri: masterUri,
      deviceId: deviceId,
      pairingToken: token,
      certificateFingerprint: certificateFingerprint,
    );
    final first = await client.syncPending(queue: queue);
    expect(first['failed'], 0, reason: 'LAN outbox failures: ${await (await terminalDb.database).query("sync_queue", columns: ["entity_type", "entity_id", "status", "last_error", "attempt_count"])}');
    expect(first['sent'], 6, reason: 'the existing restaurant order and five hotel snapshots must be delivered');
    expect((await inbox.getStats())['processed'], 6);

    final master = await masterDb.database;
    final mirrored = await master.query(
      'hotel_sync_entities',
      where: 'hotel_id = ?',
      whereArgs: [hotelId],
      orderBy: 'entity_type ASC',
    );
    expect(mirrored.map((row) => row['entity_type']), containsAll([
      'hotel_building', 'hotel_floor', 'hotel_property', 'hotel_room',
      'hotel_room_type',
    ]));
    final room = mirrored.singleWhere((row) => row['entity_type'] == 'hotel_room');
    expect(jsonDecode(room['payload_json'] as String)['room_number'], '101');

    // A second delivery has no pending work and cannot create duplicate mirror rows.
    final replay = await client.syncPending(queue: queue);
    expect(replay['sent'], 0);
    expect(await master.query('hotel_sync_entities', where: 'entity_id = ?', whereArgs: [roomId]), hasLength(1));
    client.close(force: true);
  });

}
