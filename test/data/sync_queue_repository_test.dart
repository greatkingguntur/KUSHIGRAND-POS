import 'dart:convert';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:kushigrand_pos/data/app_database.dart';
import 'package:kushigrand_pos/data/auth_repository.dart';
import 'package:kushigrand_pos/data/menu_repository.dart';
import 'package:kushigrand_pos/data/order_repository.dart';
import 'package:kushigrand_pos/data/sync_queue_repository.dart';

void main() {
  late AppDatabase database;
  late AuthSession owner;
  late OrderRepository orders;
  late SyncQueueRepository sync;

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
    final itemId = await MenuRepository(database).saveMenuItem(
      actor: owner, name: 'Tea', pricePaise: 10000,
      taxRateBasisPoints: 500, isVegetarian: true,
    );
    // This suite verifies order-outbox lifecycle independently of PR4 menu
    // catalogue events, which are intentionally queued by MenuRepository.
    await (await database.database).delete('sync_queue');
    orders = OrderRepository(database);
    sync = SyncQueueRepository(database);
    await orders.createOrder(
      actor: owner, idempotencyKey: 'order-outbox-1',
      orderType: 'takeaway',
      lines: [OrderLineInput(menuItemId: itemId, quantityMilli: 1000)],
    );
  });

  tearDown(() async => database.close());

  test('claims pending events and acknowledges them idempotently', () async {
    final batch = await sync.claimBatch(nowUtcMs: 100000, leaseDurationMs: 5000);
    expect(batch, hasLength(1));
    expect(batch.single['entity_type'], 'order');
    expect(batch.single['payload'], isA<Map<String, Object?>>());
    expect(batch.single['attempt_count'], 1);
    expect(await sync.acknowledge(batch.single['idempotency_key'] as String, nowUtcMs: 100100), isTrue);
    expect(await sync.acknowledge(batch.single['idempotency_key'] as String, nowUtcMs: 100200), isTrue);
    expect((await sync.getStats())['synced'], 1);
  });

  test('expired leases can be reclaimed after an interrupted send', () async {
    final first = await sync.claimBatch(nowUtcMs: 100000, leaseDurationMs: 5000);
    expect(first, hasLength(1));
    expect(await sync.claimBatch(nowUtcMs: 104999), isEmpty);
    final second = await sync.claimBatch(nowUtcMs: 105000, leaseDurationMs: 5000);
    expect(second, hasLength(1));
    expect(second.single['idempotency_key'], first.single['idempotency_key']);
    expect(second.single['attempt_count'], 2);
  });

  test('failed delivery uses backoff and eventually stops retrying', () async {
    final first = (await sync.claimBatch(nowUtcMs: 100000)).single;
    final key = first['idempotency_key'] as String;
    expect(await sync.recordFailure(key, error: 'Master unavailable',
      nowUtcMs: 100000, maxAttempts: 2), isTrue);
    expect(await sync.claimBatch(nowUtcMs: 100999), isEmpty);
    final second = (await sync.claimBatch(nowUtcMs: 101000)).single;
    expect(second['attempt_count'], 2);
    expect(await sync.recordFailure(key, error: 'Still unavailable',
      nowUtcMs: 101000, maxAttempts: 2), isTrue);
    expect((await sync.getStats())['failed'], 1);
    expect(await sync.claimBatch(nowUtcMs: 999999), isEmpty);
  });

  test('lists failed event diagnostics without exposing payload or idempotency key', () async {
    final event = (await sync.claimBatch(nowUtcMs: 100000)).single;
    final key = event['idempotency_key'] as String;
    expect(await sync.reject(key, reason: 'Unsupported sync event type.',
      nowUtcMs: 100100), isTrue);

    final failures = await sync.getFailedEvents();
    expect(failures, hasLength(1));
    expect(failures.single['entity_type'], 'order');
    expect(failures.single['entity_id'], isNotEmpty);
    expect(failures.single['attempt_count'], 1);
    expect(failures.single['last_error'], 'Unsupported sync event type.');
    expect(failures.single.containsKey('payload_json'), isFalse);
    expect(failures.single.containsKey('idempotency_key'), isFalse);
  });

  test('operator recovery requeues failed events without changing idempotency', () async {
    final claimed = (await sync.claimBatch(nowUtcMs: 100000)).single;
    final key = claimed['idempotency_key'] as String;
    expect(await sync.reject(key, reason: 'Temporary operator hold', nowUtcMs: 100100), isTrue);
    expect(await sync.retryFailedEvents(nowUtcMs: 100200), 1);
    final retry = (await sync.claimBatch(nowUtcMs: 100200)).single;
    expect(retry['idempotency_key'], key);
    expect(retry['attempt_count'], 1);
  });

  test('health snapshot reports queue counts and outstanding age', () async {
    final snapshot = await sync.getHealthSnapshot(nowUtcMs: 200000);
    expect(snapshot['pending'], 1);
    expect(snapshot['failed'], 0);
    expect(snapshot['oldest_outstanding_age_ms'], greaterThanOrEqualTo(0));
    expect(snapshot['last_activity_utc_ms'], isNotNull);
  });

  test('rejects invalid batch limits and unknown acknowledgements', () async {
    await expectLater(sync.claimBatch(limit: 0), throwsArgumentError);
    expect(await sync.acknowledge('not-a-real-event'), isFalse);
  });
  test('claims menu items, modifier groups and options before assignments', () async {
    final db = await database.database;
    await db.delete('sync_queue');
    final events = [
      ('a-assignment', 'menu_customization', 'assignment', {'kind': 'assignment'}),
      ('b-option', 'menu_customization', 'option', {'kind': 'option'}),
      ('c-group', 'menu_customization', 'group', {'kind': 'group'}),
      ('z-menu-item', 'menu_item', 'item', {'id': 'menu-item'}),
    ];
    for (final event in events) {
      await db.insert('sync_queue', {
        'id': event.$1, 'entity_type': event.$2, 'entity_id': event.$1,
        'operation': 'upsert', 'payload_json': jsonEncode(event.$4),
        'idempotency_key': 'key:${event.$1}', 'status': 'pending',
        'attempt_count': 0, 'created_at_utc_ms': 5000,
        'updated_at_utc_ms': 5000,
      });
    }
    final batch = await sync.claimBatch(nowUtcMs: 10000);
    expect(batch.map((row) => row['entity_id']),
      ['z-menu-item', 'c-group', 'b-option', 'a-assignment']);
  });

  test('increments local entity version once across outbox delivery retries', () async {
    final first = (await sync.claimBatch(nowUtcMs: 100000, leaseDurationMs: 1000)).single;
    final key = first['idempotency_key'] as String;
    final db = await database.database;
    final before = (await db.query('sync_entity_versions',
      where: 'entity_type = ? AND entity_id = ?',
      whereArgs: ['order', first['entity_id']])).single;
    expect(before['local_version'], 1);
    final second = (await sync.claimBatch(nowUtcMs: 101000, leaseDurationMs: 1000)).single;
    expect(second['idempotency_key'], key);
    final after = (await db.query('sync_entity_versions',
      where: 'entity_type = ? AND entity_id = ?',
      whereArgs: ['order', first['entity_id']])).single;
    expect(after['local_version'], 1);
    expect(await db.query('sync_local_version_events',
      where: 'event_id = ?', whereArgs: [key]), hasLength(1));
  });

}
