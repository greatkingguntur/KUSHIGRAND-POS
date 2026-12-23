import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:kushigrand_pos/data/app_database.dart';
import 'package:kushigrand_pos/data/sync_inbox_processor.dart';
import 'package:kushigrand_pos/services/cloud_pos_api_client.dart';
import 'package:kushigrand_pos/services/cloud_sync_reconciler.dart';

class _FakeCloudChangesClient implements CloudChangesClient {
  _FakeCloudChangesClient(this.changes);

  final List<Map<String, dynamic>> changes;

  @override
  Future<Map<String, dynamic>> pullChanges({
    required int afterSequenceId,
    int limit = 100,
  }) async {
    final page = changes.where((change) {
      final sequence = change['sequence_id'];
      return sequence is int && sequence > afterSequenceId;
    }).take(limit).toList(growable: false);
    final nextCursor = page.isEmpty
        ? afterSequenceId
        : page.last['sequence_id'] as int;
    return {
      'changes': page,
      'next_cursor': nextCursor,
      'has_more': false,
      'count': page.length,
    };
  }
}

void main() {
  late AppDatabase database;

  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  setUp(() async {
    database = AppDatabase(databasePath: inMemoryDatabasePath);
    await database.database;
  });

  tearDown(() async => database.close());

  test('cloud cursor never regresses when overlapping pulls finish out of order', () async {
    final db = await database.database;
    final first = await db.transaction((txn) =>
      CloudSyncReconciler.advanceCursor(txn, 'restaurant-1', 'device-1', 120));
    expect(first, 120);

    // A slower, older request finishes after the newer request.
    final stale = await db.transaction((txn) =>
      CloudSyncReconciler.advanceCursor(txn, 'restaurant-1', 'device-1', 80));
    expect(stale, 120);

    final latest = await db.transaction((txn) =>
      CloudSyncReconciler.advanceCursor(txn, 'restaurant-1', 'device-1', 160));
    expect(latest, 160);

    final rows = await db.query('cloud_sync_cursors',
      where: 'restaurant_id = ? AND device_id = ?',
      whereArgs: ['restaurant-1', 'device-1']);
    expect(rows.single['sequence_id'], 160);
  });

  test('rejects negative cloud cursor candidates', () async {
    final db = await database.database;
    await expectLater(
      db.transaction((txn) =>
        CloudSyncReconciler.advanceCursor(txn, 'restaurant-1', 'device-1', -1)),
      throwsArgumentError,
    );
    expect(await db.query('cloud_sync_cursors'), isEmpty);
  });
  test('reconciles Web-originated hotel events from the shared cloud feed into Android inbox', () async {
    const webSource = 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa';
    const localDevice = 'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb';
    const hotel = 'cccccccc-cccc-4ccc-8ccc-cccccccccccc';
    const roomType = 'dddddddd-dddd-4ddd-8ddd-dddddddddddd';
    const amenity = 'eeeeeeee-eeee-4eee-8eee-eeeeeeeeeeee';
    const tariff = 'ffffffff-ffff-4fff-8fff-ffffffffffff';

    final feed = _FakeCloudChangesClient([
      {
        'sequence_id': 1, 'source_device_id': webSource,
        'idempotency_key': 'web-property-event-1',
        'entity_type': 'hotel_property', 'entity_id': hotel,
        'operation': 'upsert',
        'payload': {'id': hotel, 'restaurant_id': 'restaurant-cloud-hotel'},
      },
      {
        'sequence_id': 2, 'source_device_id': webSource,
        'idempotency_key': 'web-room-type-event-2',
        'entity_type': 'hotel_room_type', 'entity_id': roomType,
        'operation': 'upsert',
        'payload': {'id': roomType, 'hotel_id': hotel, 'name': 'Deluxe'},
      },
      {
        'sequence_id': 3, 'source_device_id': webSource,
        'idempotency_key': 'web-amenity-event-3',
        'entity_type': 'hotel_amenity', 'entity_id': amenity,
        'operation': 'upsert',
        'payload': {'id': amenity, 'hotel_id': hotel, 'name': 'Pool'},
      },
      {
        'sequence_id': 4, 'source_device_id': webSource,
        'idempotency_key': 'web-tariff-event-4',
        'entity_type': 'hotel_tariff', 'entity_id': tariff,
        'operation': 'upsert',
        'payload': {
          'id': tariff, 'hotel_id': hotel, 'room_type_id': roomType,
          'name': 'Weekend', 'code': 'WKND', 'base_rate': 8500,
        },
      },
    ]);

    final reconciler = CloudSyncReconciler(database);
    final first = await reconciler.pullAndApply(
      client: feed,
      restaurantId: 'restaurant-cloud-hotel',
      deviceId: localDevice,
    );
    expect(first.cursor, 4);
    expect(first.received, 4);
    expect(first.processed, 4);
    expect(first.rejected, 0);

    final db = await database.database;
    final rows = await db.query('hotel_sync_entities',
      where: 'hotel_id = ?', whereArgs: [hotel]);
    expect(rows.map((row) => row['entity_type']), containsAll([
      'hotel_property', 'hotel_room_type', 'hotel_amenity', 'hotel_tariff',
    ]));
    final version = (await db.query('sync_entity_versions',
      where: 'entity_type = ? AND entity_id = ?',
      whereArgs: ['hotel_tariff', tariff])).single;
    expect(version['remote_version'], 4);

    final replay = await reconciler.pullAndApply(
      client: feed,
      restaurantId: 'restaurant-cloud-hotel',
      deviceId: localDevice,
    );
    expect(replay.cursor, 4);
    expect(replay.received, 0);
    expect(replay.processed, 0);
    expect(await db.query('hotel_sync_entities',
      where: 'entity_type = ? AND entity_id = ?',
      whereArgs: ['hotel_tariff', tariff]), hasLength(1));
  });


}
