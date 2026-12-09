import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:kushigrand_pos/data/app_database.dart';
import 'package:kushigrand_pos/data/auth_repository.dart';
import 'package:kushigrand_pos/data/menu_repository.dart';
import 'package:kushigrand_pos/data/stock_repository.dart';

void main() {
  late AppDatabase database;
  late AuthRepository auth;
  late AuthSession owner;
  late StockRepository stock;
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
    teaId = await MenuRepository(database).saveMenuItem(actor: owner,
      name: 'Tea', sku: 'TEA-001', pricePaise: 10000, taxRateBasisPoints: 500, isVegetarian: true);
    stock = StockRepository(database);
  });

  tearDown(() async => database.close());

  test('enables stock tracking and applies idempotent restock adjustments', () async {
    await stock.enableTracking(actor: owner, menuItemId: teaId,
      openingQuantityMilli: 10000, lowStockThresholdMilli: 2000,
      idempotencyKey: 'opening-tea');
    expect((await stock.getInventory(actor: owner)).single['stock_quantity_milli'], 10000);
    final openingEvents = await (await database.database).query('sync_queue',
      where: "entity_type = 'stock_movement' AND entity_id = ?",
      whereArgs: ['opening-tea']);
    expect(openingEvents, isEmpty);
    final after = await stock.adjustStock(actor: owner, menuItemId: teaId,
      quantityDeltaMilli: 5000, reason: 'Supplier delivery', idempotencyKey: 'restock-tea-1');
    expect(after, 15000);
    expect(await stock.adjustStock(actor: owner, menuItemId: teaId,
      quantityDeltaMilli: 5000, reason: 'Supplier delivery', idempotencyKey: 'restock-tea-1'), 15000);
    expect((await stock.getMovementHistory(teaId, actor: owner)), hasLength(2));
    final queue = await (await database.database).query('sync_queue',
      where: "entity_type = 'stock_movement' AND entity_id = ?",
      whereArgs: ['restock-tea-1']);
    expect(queue, hasLength(1));
    expect(queue.single['payload_json'], contains('TEA-001'));
  });

  test('blocks staff without inventory permission from reading stock data', () async {
    await stock.enableTracking(actor: owner, menuItemId: teaId,
      openingQuantityMilli: 1000, lowStockThresholdMilli: 0,
      idempotencyKey: 'restricted-opening');
    await stock.adjustStock(actor: owner, menuItemId: teaId,
      quantityDeltaMilli: 1000, reason: 'Delivery', idempotencyKey: 'restricted-restock');
    await auth.createStaff(actor: owner, displayName: 'Stock Server',
      pin: '6789', role: 'server');
    final server = await auth.signIn(displayName: 'Stock Server', pin: '6789');
    await expectLater(stock.getInventory(actor: server),
      throwsA(isA<AuthException>()));
    await expectLater(stock.getMovementHistory(teaId, actor: server),
      throwsA(isA<AuthException>()));
  });

  test('rejects stock below zero and invalid adjustments', () async {
    await stock.enableTracking(actor: owner, menuItemId: teaId,
      openingQuantityMilli: 1000, lowStockThresholdMilli: 0,
      idempotencyKey: 'opening-small');
    await expectLater(stock.adjustStock(actor: owner, menuItemId: teaId,
      quantityDeltaMilli: -2000, reason: 'Correction', idempotencyKey: 'negative'),
      throwsA(isA<StateError>()));
    await expectLater(stock.adjustStock(actor: owner, menuItemId: teaId,
      quantityDeltaMilli: 0, reason: 'No change', idempotencyKey: 'zero'),
      throwsA(isA<ArgumentError>()));
    expect((await stock.getInventory(actor: owner)).single['stock_quantity_milli'], 1000);
  });

  test('low stock filter returns only tracked items at or below threshold', () async {
    await stock.enableTracking(actor: owner, menuItemId: teaId,
      openingQuantityMilli: 1000, lowStockThresholdMilli: 2000,
      idempotencyKey: 'opening-low');
    expect(await stock.getInventory(actor: owner, lowStockOnly: true), hasLength(1));
  });
}
