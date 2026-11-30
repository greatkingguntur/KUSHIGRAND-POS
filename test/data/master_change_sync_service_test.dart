import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:kushigrand_pos/data/app_database.dart';
import 'package:kushigrand_pos/data/master_change_cursor_repository.dart';
import 'package:kushigrand_pos/data/master_change_sync_service.dart';
import 'package:kushigrand_pos/services/lan_sync_transport.dart';

class _FakeMasterFeed implements MasterChangeFeedClient {
  _FakeMasterFeed(this.page);
  MasterChangePage page;
  bool fail = false;

  @override
  Future<MasterChangePage> fetchMasterChanges({
    int afterSequence = 0,
    int limit = 100,
  }) async {
    if (fail) throw StateError('Simulated feed outage');
    return page;
  }
}

void main() {
  late AppDatabase database;
  late MasterChangeCursorRepository cursors;

  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  setUp(() async {
    database = AppDatabase(databasePath: inMemoryDatabasePath);
    await database.database;
    cursors = MasterChangeCursorRepository(database);
    final db = await database.database;
    await db.insert('ingredients', {
      'id': 'flour', 'name': 'Flour', 'unit_code': 'g',
      'stock_quantity_milli': 10000, 'low_stock_threshold_milli': 1000,
      'is_active': 1, 'created_at_utc_ms': 1000, 'updated_at_utc_ms': 1000,
    });
  });

  tearDown(() async => database.close());

  Map<String, Object?> movement({
    required int sequence,
    required String source,
    required String key,
    required int delta,
  }) => {
    'sequence': sequence,
    'entity_type': 'ingredient_movement',
    'entity_id': key,
    'source_device_id': source,
    'payload': {
      'ingredient_id': 'flour',
      'movement_type': 'restock',
      'quantity_delta_milli': delta,
      'idempotency_key': key,
      'reason': 'Supplier delivery',
      'created_at_utc_ms': 2000 + sequence,
    },
  };

  test('skips own echoed movement and advances the feed cursor', () async {
    final client = _FakeMasterFeed(MasterChangePage(
      changes: [movement(sequence: 1, source: 'terminal-A', key: 'own-1', delta: 5000)],
      nextCursor: 1,
    ));
    final result = await MasterChangeSyncService(
      database: database, client: client,
      masterIdentity: 'master-cert', localDeviceId: 'terminal-A',
    ).syncOnce();

    final db = await database.database;
    expect(result.applied, 1);
    expect((await db.query('ingredients')).single['stock_quantity_milli'], 10000);
    expect(await db.query('ingredient_movements'), isEmpty);
    expect(await cursors.read('master-cert'), 1);
  });

  test('applies remote movement exactly once when the page is replayed', () async {
    final event = movement(sequence: 1, source: 'terminal-B', key: 'restock-1', delta: 5000);
    final client = _FakeMasterFeed(MasterChangePage(changes: [event], nextCursor: 1));
    final service = MasterChangeSyncService(
      database: database, client: client,
      masterIdentity: 'master-cert', localDeviceId: 'terminal-A',
    );

    await service.syncOnce();
    // Simulate recovery from a crash after the business transaction committed
    // but before the cursor write by resetting only the cursor to its old value.
    await database.database.then((db) => db.delete('master_change_cursors'));
    await service.syncOnce();

    final db = await database.database;
    expect((await db.query('ingredients')).single['stock_quantity_milli'], 15000);
    expect(await db.query('ingredient_movements',
      where: 'idempotency_key = ?', whereArgs: ['master:terminal-B:restock-1']), hasLength(1));
    expect(await cursors.read('master-cert'), 1);
  });

  test('failed page leaves stock and cursor unchanged', () async {
    final client = _FakeMasterFeed(MasterChangePage(
      changes: [movement(sequence: 1, source: 'terminal-B', key: 'restock-2', delta: -20000)],
      nextCursor: 1,
    ));
    final service = MasterChangeSyncService(
      database: database, client: client,
      masterIdentity: 'master-cert', localDeviceId: 'terminal-A',
    );

    await expectLater(service.syncOnce(), throwsA(isA<StateError>()));
    final db = await database.database;
    expect((await db.query('ingredients')).single['stock_quantity_milli'], 10000);
    expect(await db.query('ingredient_movements'), isEmpty);
    expect(await cursors.read('master-cert'), 0);
  });
  test('rejects a page with a missing sequence without applying or advancing', () async {
    final client = _FakeMasterFeed(MasterChangePage(
      changes: [
        movement(sequence: 2, source: 'terminal-B', key: 'gap-2', delta: 5000),
      ],
      nextCursor: 2,
    ));
    final service = MasterChangeSyncService(
      database: database, client: client,
      masterIdentity: 'master-cert', localDeviceId: 'terminal-A',
    );

    await expectLater(service.syncOnce(), throwsA(isA<FormatException>()));
    final db = await database.database;
    expect((await db.query('ingredients')).single['stock_quantity_milli'], 10000);
    expect(await db.query('ingredient_movements'), isEmpty);
    expect(await cursors.read('master-cert'), 0);
  });

  test('rejects out-of-order events before applying any part of the page', () async {
    final client = _FakeMasterFeed(MasterChangePage(
      changes: [
        movement(sequence: 1, source: 'terminal-B', key: 'ordered-1', delta: 1000),
        movement(sequence: 3, source: 'terminal-B', key: 'ordered-3', delta: 1000),
      ],
      nextCursor: 3,
    ));
    final service = MasterChangeSyncService(
      database: database, client: client,
      masterIdentity: 'master-cert', localDeviceId: 'terminal-A',
    );

    await expectLater(service.syncOnce(), throwsA(isA<FormatException>()));
    final db = await database.database;
    expect((await db.query('ingredients')).single['stock_quantity_milli'], 10000);
    expect(await db.query('ingredient_movements'), isEmpty);
    expect(await cursors.read('master-cert'), 0);
  });

}
