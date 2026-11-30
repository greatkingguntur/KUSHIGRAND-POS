import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:kushigrand_pos/data/app_database.dart';
import 'package:kushigrand_pos/data/auth_repository.dart';
import 'package:kushigrand_pos/data/device_repository.dart';
import 'package:kushigrand_pos/data/sync_inbox_processor.dart';
import 'package:kushigrand_pos/data/sync_inbox_repository.dart';

void main() {
  late AppDatabase database;
  late SyncInboxRepository inbox;
  late SyncInboxProcessor processor;
  late String deviceId;
  late String pairingToken;

  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  setUp(() async {
    database = AppDatabase(databasePath: inMemoryDatabasePath);
    await database.database;
    final auth = AuthRepository(database);
    await auth.bootstrapOwner(displayName: 'Owner', pin: '1234');
    final owner = await auth.signIn(displayName: 'Owner', pin: '1234');
    final terminal = await DeviceRepository(database).registerTerminal(
      actor: owner, deviceName: 'Kitchen terminal');
    deviceId = terminal.deviceId;
    pairingToken = terminal.pairingToken;
    inbox = SyncInboxRepository(database);
    processor = SyncInboxProcessor(database);
  });

  tearDown(() async => database.close());

  Future<void> receive({
    required String type,
    required String id,
    required String key,
    required Map<String, Object?> payload,
  }) => inbox.receive(
    sourceDeviceId: deviceId,
    pairingToken: pairingToken,
    entityType: type,
    entityId: id,
    operation: 'upsert',
    idempotencyKey: key,
    payload: payload,
    receivedAtUtcMs: 2000,
  );

  test('creates ingredient at zero then applies opening movement exactly once', () async {
    await receive(
      type: 'ingredient',
      id: 'ingredient-flour',
      key: 'ingredient:ingredient-flour:1000',
      payload: {
        'id': 'ingredient-flour',
        'name': 'Flour',
        'unit_code': 'g',
        'stock_quantity_milli': 5000,
        'low_stock_threshold_milli': 1000,
        'is_active': true,
        'created_at_utc_ms': 1000,
        'updated_at_utc_ms': 1000,
      },
    );
    expect(await processor.processReceived(), 
      isA<InboxProcessResult>().having((r) => r.processed, 'processed', 1));

    var db = await database.database;
    expect((await db.query('ingredients')).single['stock_quantity_milli'], 0);

    final movement = {
      'ingredient_id': 'ingredient-flour',
      'movement_type': 'opening',
      'quantity_delta_milli': 5000,
      'idempotency_key': 'ingredient-opening:ingredient-flour',
      'reason': 'Opening balance',
      'created_at_utc_ms': 1001,
    };
    await receive(
      type: 'ingredient_movement',
      id: 'ingredient-opening:ingredient-flour',
      key: 'opening-event-1',
      payload: movement,
    );
    expect((await processor.processReceived()).processed, 1);

    await receive(
      type: 'ingredient_movement',
      id: 'ingredient-opening:ingredient-flour',
      key: 'opening-event-retry',
      payload: movement,
    );
    final retry = await processor.processReceived();
    expect(retry.processed, 1);
    expect(retry.rejected, 0);

    db = await database.database;
    expect((await db.query('ingredients')).single['stock_quantity_milli'], 5000);
    expect(await db.query('ingredient_movements',
      where: 'idempotency_key = ?',
      whereArgs: ['sync:$deviceId:ingredient-opening:ingredient-flour']), hasLength(1));
  });

  test('rejects a conflicting replay of an ingredient movement without changing stock', () async {
    await receive(
      type: 'ingredient',
      id: 'ingredient-oil',
      key: 'ingredient:ingredient-oil:1000',
      payload: {
        'id': 'ingredient-oil',
        'name': 'Oil',
        'unit_code': 'ml',
        'low_stock_threshold_milli': 0,
        'is_active': true,
        'created_at_utc_ms': 1000,
        'updated_at_utc_ms': 1000,
      },
    );
    await processor.processReceived();

    Future<Map<String, Object?>> movement(int delta) async => {
      'ingredient_id': 'ingredient-oil',
      'movement_type': 'restock',
      'quantity_delta_milli': delta,
      'idempotency_key': 'oil-restock-1',
      'reason': 'Supplier delivery',
      'created_at_utc_ms': 1100,
    };
    await receive(
      type: 'ingredient_movement',
      id: 'oil-restock-1',
      key: 'oil-restock-original',
      payload: await movement(3000),
    );
    expect((await processor.processReceived()).processed, 1);

    await receive(
      type: 'ingredient_movement',
      id: 'oil-restock-1',
      key: 'oil-restock-conflict',
      payload: await movement(4000),
    );
    final conflict = await processor.processReceived();
    expect(conflict.processed, 0);
    expect(conflict.rejected, 1);

    final db = await database.database;
    expect((await db.query('ingredients')).single['stock_quantity_milli'], 3000);
    expect(await db.query('ingredient_movements',
      where: 'idempotency_key = ?',
      whereArgs: ['sync:$deviceId:oil-restock-1']), hasLength(1));
  });

  test('master inventory change feed is authenticated, ordered and idempotent', () async {
    await receive(
      type: 'ingredient',
      id: 'ingredient-rice',
      key: 'ingredient:ingredient-rice:1000',
      payload: {
        'id': 'ingredient-rice',
        'name': 'Rice',
        'unit_code': 'g',
        'low_stock_threshold_milli': 500,
        'is_active': true,
        'created_at_utc_ms': 1000,
        'updated_at_utc_ms': 1000,
      },
    );
    expect((await processor.processReceived()).processed, 1);

    final movement = {
      'ingredient_id': 'ingredient-rice',
      'movement_type': 'restock',
      'quantity_delta_milli': 2500,
      'idempotency_key': 'rice-delivery-001',
      'reason': 'Supplier delivery',
      'created_at_utc_ms': 1100,
    };
    await receive(
      type: 'ingredient_movement',
      id: 'rice-delivery-001',
      key: 'rice-delivery-event-1',
      payload: movement,
    );
    expect((await processor.processReceived()).processed, 1);

    await receive(
      type: 'ingredient_movement',
      id: 'rice-delivery-001',
      key: 'rice-delivery-event-retry',
      payload: movement,
    );
    expect((await processor.processReceived()).processed, 1);

    final firstPage = await inbox.getMasterChanges(
      deviceId: deviceId,
      pairingToken: pairingToken,
      afterSequence: 0,
      limit: 1,
    );
    expect(firstPage, hasLength(1));
    expect(firstPage.single['entity_type'], 'ingredient');
    final cursor = firstPage.single['sequence'] as int;

    final secondPage = await inbox.getMasterChanges(
      deviceId: deviceId,
      pairingToken: pairingToken,
      afterSequence: cursor,
      limit: 10,
    );
    expect(secondPage, hasLength(1));
    expect(secondPage.single['entity_type'], 'ingredient_movement');
    expect(secondPage.single['idempotency_key'], 'rice-delivery-001');

    final emptyPage = await inbox.getMasterChanges(
      deviceId: deviceId,
      pairingToken: pairingToken,
      afterSequence: secondPage.single['sequence'] as int,
    );
    expect(emptyPage, isEmpty);

    await expectLater(
      inbox.getMasterChanges(
        deviceId: deviceId,
        pairingToken: 'invalid-pairing-token',
        afterSequence: 0,
      ),
      throwsA(isA<StateError>()),
    );
  });

}
