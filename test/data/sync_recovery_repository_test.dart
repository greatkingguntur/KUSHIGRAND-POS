import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:kushigrand_pos/data/app_database.dart';
import 'package:kushigrand_pos/data/sync_recovery_repository.dart';

void main() {
  late AppDatabase database;
  late SyncRecoveryRepository recovery;

  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  setUp(() async {
    database = AppDatabase(databasePath: inMemoryDatabasePath);
    await database.database;
    recovery = SyncRecoveryRepository(database);
  });

  tearDown(() async => database.close());

  test('retries a reviewed dead-letter without changing its payload or key', () async {
    final db = await database.database;
    await db.insert('sync_queue', {
      'id': 'dead-letter-1',
      'entity_type': 'order',
      'entity_id': 'order-1',
      'operation': 'upsert',
      'payload_json': '{"id":"order-1","total_paise":12500}',
      'idempotency_key': 'device-a:order-1',
      'status': 'failed',
      'attempt_count': 8,
      'next_attempt_utc_ms': null,
      'last_error': 'Temporary network outage',
      'created_at_utc_ms': 100,
      'updated_at_utc_ms': 200,
    });

    expect(await recovery.retryDeadLetter('device-a:order-1', nowUtcMs: 300), isTrue);
    final row = (await db.query('sync_queue')).single;
    expect(row['status'], 'pending');
    expect(row['attempt_count'], 0);
    expect(row['next_attempt_utc_ms'], isNull);
    expect(row['last_error'], isNull);
    expect(row['payload_json'], '{"id":"order-1","total_paise":12500}');
    expect(row['idempotency_key'], 'device-a:order-1');
    expect(row['updated_at_utc_ms'], 300);
  });

  test('does not retry missing, pending or already acknowledged events', () async {
    expect(await recovery.retryDeadLetter('missing'), isFalse);
    final db = await database.database;
    await db.insert('sync_queue', {
      'id': 'pending-1',
      'entity_type': 'order',
      'entity_id': 'order-2',
      'operation': 'upsert',
      'payload_json': '{"id":"order-2"}',
      'idempotency_key': 'device-a:order-2',
      'status': 'pending',
      'attempt_count': 0,
      'created_at_utc_ms': 100,
      'updated_at_utc_ms': 100,
    });
    expect(await recovery.retryDeadLetter('device-a:order-2'), isFalse);
    expect(await recovery.retryDeadLetter('device-a:order-2'), isFalse);
  });

  test('diagnostics summarize queue and inbox without leaking payloads or keys', () async {
    final db = await database.database;
    await db.insert('sync_queue', {
      'id': 'failed-1',
      'entity_type': 'payment',
      'entity_id': 'payment-1',
      'operation': 'upsert',
      'payload_json': '{"secret":"not-for-diagnostics"}',
      'idempotency_key': 'private-key',
      'status': 'failed',
      'attempt_count': 8,
      'last_error': 'Server unavailable',
      'created_at_utc_ms': 100,
      'updated_at_utc_ms': 200,
    });
    await db.insert('sync_inbox', {
      'id': 'rejected-1',
      'source_kind': 'cloud',
      'source_device_id': 'source-1',
      'entity_type': 'menu_item',
      'entity_id': 'item-1',
      'operation': 'upsert',
      'payload_json': '{"id":"item-1"}',
      'idempotency_key': 'source-1:cloud:1',
      'status': 'rejected',
      'received_at_utc_ms': 150,
      'last_error': 'Unsupported sync event type.',
    });

    final result = await recovery.getDiagnostics();
    expect((result['outbox'] as Map)['failed'], 1);
    expect((result['inbox'] as Map)['rejected'], 1);
    final deadLetters = result['dead_letters'] as List<Map<String, Object?>>;
    expect(deadLetters.single['entity_type'], 'payment');
    expect(deadLetters.single.containsKey('payload_json'), isFalse);
    expect(deadLetters.single.containsKey('idempotency_key'), isFalse);
    final rejected = result['rejected_inbox_events'] as List<Map<String, Object?>>;
    expect(rejected.single['last_error'], 'Unsupported sync event type.');
    expect(rejected.single.containsKey('payload_json'), isFalse);
  });

  test('validates diagnostics page size and empty recovery key', () async {
    await expectLater(recovery.getDiagnostics(recentFailureLimit: 0), throwsArgumentError);
    await expectLater(recovery.retryDeadLetter('  '), throwsArgumentError);
  });
  test('retries a dead letter by opaque row id without changing identity or payload', () async {
    final db = await database.database;
    await db.insert('sync_queue', {
      'id': 'dead-letter-by-id', 'entity_type': 'order',
      'entity_id': 'order-opaque', 'operation': 'upsert',
      'payload_json': '{"id":"order-opaque","total_paise":500}',
      'idempotency_key': 'device-b:order-opaque', 'status': 'failed',
      'attempt_count': 8, 'next_attempt_utc_ms': null,
      'last_error': 'network unavailable',
      'created_at_utc_ms': 10, 'updated_at_utc_ms': 20,
    });
    expect(await recovery.retryDeadLetterById('dead-letter-by-id', nowUtcMs: 30), isTrue);
    final row = (await db.query('sync_queue')).single;
    expect(row['status'], 'pending');
    expect(row['idempotency_key'], 'device-b:order-opaque');
    expect(row['payload_json'], '{"id":"order-opaque","total_paise":500}');
    expect(row['attempt_count'], 0);
    expect(await recovery.retryDeadLetterById('dead-letter-by-id'), isFalse);
  });

}
