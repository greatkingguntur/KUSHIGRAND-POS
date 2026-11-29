import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:kushigrand_pos/data/app_database.dart';
import 'package:kushigrand_pos/data/sync_inbox_repository.dart';

void main() {
  late AppDatabase database;
  late SyncInboxRepository inbox;

  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  setUp(() async {
    database = AppDatabase(databasePath: inMemoryDatabasePath);
    await database.database;
    inbox = SyncInboxRepository(database);
  });

  tearDown(() async => database.close());

  test('persists an incoming event and returns it in receive order', () async {
    final receipt = await inbox.receive(
      sourceDeviceId: 'terminal-1', entityType: 'order', entityId: 'order-1',
      operation: 'upsert', idempotencyKey: 'order:terminal-1:1',
      payload: {'id': 'order-1', 'total_paise': 12500},
      receivedAtUtcMs: 1000,
    );
    expect(receipt.duplicate, isFalse);
    expect(receipt.status, 'received');
    final rows = await inbox.getReceived();
    expect(rows, hasLength(1));
    expect(rows.single['source_device_id'], 'terminal-1');
    expect(rows.single['payload_json'], '{"id":"order-1","total_paise":12500}');
  });

  test('same event retry is acknowledged as duplicate without another row', () async {
    final args = {
      'sourceDeviceId': 'terminal-1', 'entityType': 'order',
      'entityId': 'order-1', 'operation': 'upsert',
      'idempotencyKey': 'order:terminal-1:1',
      'payload': <String, Object?>{'id': 'order-1', 'total_paise': 12500},
      'receivedAtUtcMs': 1000,
    };
    final first = await inbox.receive(
      sourceDeviceId: args['sourceDeviceId']! as String,
      entityType: args['entityType']! as String,
      entityId: args['entityId']! as String,
      operation: args['operation']! as String,
      idempotencyKey: args['idempotencyKey']! as String,
      payload: args['payload']! as Map<String, Object?>,
      receivedAtUtcMs: args['receivedAtUtcMs']! as int,
    );
    final second = await inbox.receive(
      sourceDeviceId: args['sourceDeviceId']! as String,
      entityType: args['entityType']! as String,
      entityId: args['entityId']! as String,
      operation: args['operation']! as String,
      idempotencyKey: args['idempotencyKey']! as String,
      payload: args['payload']! as Map<String, Object?>,
      receivedAtUtcMs: 2000,
    );
    expect(second.id, first.id);
    expect(second.duplicate, isTrue);
    expect(await inbox.getReceived(), hasLength(1));
  });

  test('rejects reuse of an idempotency key for different content', () async {
    await inbox.receive(sourceDeviceId: 'terminal-1', entityType: 'order',
      entityId: 'order-1', operation: 'upsert', idempotencyKey: 'same-key',
      payload: {'id': 'order-1'});
    await expectLater(inbox.receive(sourceDeviceId: 'terminal-1',
      entityType: 'order', entityId: 'order-2', operation: 'upsert',
      idempotencyKey: 'same-key', payload: {'id': 'order-2'}),
      throwsStateError);
  });

  test('validates envelope and payload limits', () async {
    await expectLater(inbox.receive(sourceDeviceId: ' ', entityType: 'order',
      entityId: '1', operation: 'upsert', idempotencyKey: 'k', payload: {}),
      throwsArgumentError);
    await expectLater(inbox.receive(sourceDeviceId: 'd', entityType: 'order',
      entityId: '1', operation: 'patch', idempotencyKey: 'k', payload: {}),
      throwsArgumentError);
    await expectLater(inbox.receive(sourceDeviceId: 'd', entityType: 'order',
      entityId: '1', operation: 'upsert', idempotencyKey: 'k',
      payload: {'data': List<String>.filled(1024 * 1024, 'x').join()}), throwsArgumentError);
  });

  test('validates retrieval limit and reports inbox counters', () async {
    await inbox.receive(sourceDeviceId: 'terminal-1', entityType: 'payment',
      entityId: 'payment-1', operation: 'upsert',
      idempotencyKey: 'payment:terminal-1:1', payload: {'amount_paise': 500});
    await expectLater(inbox.getReceived(limit: 0), throwsArgumentError);
    expect(await inbox.getStats(), {'received': 1, 'processed': 0, 'rejected': 0});
  });
}
