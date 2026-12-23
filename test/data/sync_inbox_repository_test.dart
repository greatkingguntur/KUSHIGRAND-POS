import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:kushigrand_pos/data/app_database.dart';
import 'package:kushigrand_pos/data/auth_repository.dart';
import 'package:kushigrand_pos/data/device_repository.dart';
import 'package:kushigrand_pos/data/sync_inbox_repository.dart';

void main() {
  late AppDatabase database;
  late SyncInboxRepository inbox;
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
    final paired = await DeviceRepository(database).registerTerminal(
      actor: owner, deviceName: 'Front counter');
    deviceId = paired.deviceId;
    pairingToken = paired.pairingToken;
    inbox = SyncInboxRepository(database);
  });

  tearDown(() async => database.close());

  Future<dynamic> receive({String? source, String? token, String? entity,
      String? key, Map<String, Object?> payload = const {'id': 'order-1'},
      String operation = 'upsert'}) => inbox.receive(
    sourceDeviceId: source ?? deviceId,
    pairingToken: token ?? pairingToken,
    entityType: 'order',
    entityId: entity ?? 'order-1',
    operation: operation,
    idempotencyKey: key ?? 'order:terminal-1:1',
    payload: payload,
    receivedAtUtcMs: 1000,
  );

  test('persists an authenticated incoming event', () async {
    final receipt = await receive(payload: {'id': 'order-1', 'total_paise': 12500});
    expect(receipt.duplicate, isFalse);
    expect(receipt.status, 'received');
    final rows = await inbox.getReceived();
    expect(rows, hasLength(1));
    expect(rows.single['source_device_id'], deviceId);
    expect(rows.single['payload_json'], '{"id":"order-1","total_paise":12500}');
  });

  test('same event retry is acknowledged as duplicate without another row', () async {
    final first = await receive();
    final second = await receive();
    expect(second.id, first.id);
    expect(second.duplicate, isTrue);
    expect(await inbox.getReceived(), hasLength(1));
  });

  test('rejects reuse of an idempotency key for different content', () async {
    await receive();
    await expectLater(receive(entity: 'order-2', payload: {'id': 'order-2'}),
      throwsStateError);
  });

  test('rejects unknown, revoked and incorrectly authenticated devices', () async {
    await expectLater(receive(source: 'unknown-device'), throwsStateError);
    await expectLater(receive(token: 'wrong-secret'), throwsStateError);
    final auth = AuthRepository(database);
    final owner = await auth.signIn(displayName: 'Owner', pin: '1234');
    await DeviceRepository(database).revokeTerminal(actor: owner, deviceId: deviceId);
    await expectLater(receive(), throwsStateError);
    expect(await inbox.getReceived(), isEmpty);
  });


  test('scopes identical idempotency keys independently to each terminal', () async {
    final auth = AuthRepository(database);
    final owner = await auth.signIn(displayName: 'Owner', pin: '1234');
    final second = await DeviceRepository(database).registerTerminal(
      actor: owner, deviceName: 'Counter 2');

    final firstReceipt = await inbox.receive(
      sourceDeviceId: deviceId, pairingToken: pairingToken,
      entityType: 'order', entityId: 'order-terminal-1',
      operation: 'upsert', idempotencyKey: 'local-order-1',
      payload: {'id': 'order-terminal-1'}, receivedAtUtcMs: 1000,
    );
    final secondReceipt = await inbox.receive(
      sourceDeviceId: second.deviceId, pairingToken: second.pairingToken,
      entityType: 'order', entityId: 'order-terminal-2',
      operation: 'upsert', idempotencyKey: 'local-order-1',
      payload: {'id': 'order-terminal-2'}, receivedAtUtcMs: 1001,
    );

    expect(firstReceipt.duplicate, isFalse);
    expect(secondReceipt.duplicate, isFalse);
    expect(secondReceipt.id, isNot(firstReceipt.id));
    expect(await inbox.getReceived(), hasLength(2));

    final retry = await inbox.receive(
      sourceDeviceId: second.deviceId, pairingToken: second.pairingToken,
      entityType: 'order', entityId: 'order-terminal-2',
      operation: 'upsert', idempotencyKey: 'local-order-1',
      payload: {'id': 'order-terminal-2'}, receivedAtUtcMs: 1002,
    );
    expect(retry.duplicate, isTrue);
    expect(retry.id, secondReceipt.id);
    expect(await inbox.getReceived(), hasLength(2));
  });

  test('validates envelope and payload limits', () async {
    final valid = await inbox.receive(sourceDeviceId: deviceId, pairingToken: pairingToken,
      entityType: 'order', entityId: '1', operation: 'upsert',
      idempotencyKey: 'k', payload: {});
    expect(valid.status, 'received');
    await expectLater(inbox.receive(sourceDeviceId: deviceId, pairingToken: pairingToken,
      entityType: 'order', entityId: '1', operation: 'patch',
      idempotencyKey: 'k2', payload: {}), throwsArgumentError);
    await expectLater(inbox.receive(sourceDeviceId: deviceId, pairingToken: pairingToken,
      entityType: 'order', entityId: '1', operation: 'upsert',
      idempotencyKey: 'k3', payload: {'data': List<String>.filled(1024 * 1024, 'x').join()}),
      throwsArgumentError);
  });

  test('LAN and Cloud copies of one origin event converge on one inbox receipt', () async {
    const eventId = 'shared-hotel-room-event-0001';
    const entityId = 'hotel-room-shared-1';
    final payload = {
      'id': entityId,
      'hotel_id': 'hotel-shared',
      'room_number': '101',
    };
    final lan = await inbox.receive(
      sourceDeviceId: deviceId,
      pairingToken: pairingToken,
      entityType: 'hotel_room',
      entityId: entityId,
      operation: 'upsert',
      idempotencyKey: eventId,
      payload: payload,
      receivedAtUtcMs: 1000,
    );
    final cloud = await inbox.receiveCloud(
      sourceDeviceId: deviceId,
      sequenceId: 77,
      entityType: 'hotel_room',
      entityId: entityId,
      operation: 'upsert',
      idempotencyKey: eventId,
      payload: payload,
      receivedAtUtcMs: 1001,
    );

    expect(lan.duplicate, isFalse);
    expect(cloud.duplicate, isTrue);
    expect(cloud.id, lan.id);
    final row = (await (await database.database).query(
      'sync_inbox', where: 'id = ?', whereArgs: [lan.id],
    )).single;
    expect(row['remote_version'], 77);
    expect(row['idempotency_key'], '$deviceId:$eventId');
  });

  test('stores cloud events idempotently without LAN pairing credentials', () async {
    const source = 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa';
    final first = await inbox.receiveCloud(
      sourceDeviceId: source, sequenceId: 17, entityType: 'order',
      entityId: 'cloud-order-17', operation: 'upsert',
      payload: {'id': 'cloud-order-17', 'total_paise': 500},
      receivedAtUtcMs: 1700,
    );
    final retry = await inbox.receiveCloud(
      sourceDeviceId: source, sequenceId: 17, entityType: 'order',
      entityId: 'cloud-order-17', operation: 'upsert',
      payload: {'id': 'cloud-order-17', 'total_paise': 500},
      receivedAtUtcMs: 1701,
    );
    expect(first.duplicate, isFalse);
    expect(retry.duplicate, isTrue);
    expect(retry.id, first.id);
    final rows = await inbox.getReceived();
    expect(rows, hasLength(1));
    expect(rows.single['source_kind'], 'cloud');
    expect(rows.single['idempotency_key'], '$source:cloud:17');
    await expectLater(inbox.receiveCloud(
      sourceDeviceId: source, sequenceId: 17, entityType: 'order',
      entityId: 'different-order', operation: 'upsert',
      payload: {'id': 'different-order'},
    ), throwsStateError);
  });

  test('cloud and LAN copies share the original event identity', () async {
    const key = 'shared-event-identity-0001';
    final lan = await inbox.receive(
      sourceDeviceId: deviceId, pairingToken: pairingToken,
      entityType: 'order', entityId: 'shared-order', operation: 'upsert',
      idempotencyKey: key, payload: {'id': 'shared-order', 'total_paise': 900},
    );
    final cloud = await inbox.receiveCloud(
      sourceDeviceId: deviceId, sequenceId: 42,
      entityType: 'order', entityId: 'shared-order', operation: 'upsert',
      idempotencyKey: key,
      payload: {'id': 'shared-order', 'total_paise': 900},
    );
    expect(cloud.duplicate, isTrue);
    expect(cloud.id, lan.id);
    expect(await inbox.getReceived(), hasLength(1));
  });

  test('cross-transport duplicate comparison ignores JSON object key order', () async {
    const key = 'shared-event-identity-0003';
    final lan = await inbox.receive(
      sourceDeviceId: deviceId, pairingToken: pairingToken,
      entityType: 'order', entityId: 'shared-order-3', operation: 'upsert',
      idempotencyKey: key,
      payload: {'id': 'shared-order-3', 'details': {'a': 1, 'b': 2}},
    );
    final cloud = await inbox.receiveCloud(
      sourceDeviceId: deviceId, sequenceId: 44,
      entityType: 'order', entityId: 'shared-order-3', operation: 'upsert',
      idempotencyKey: key,
      payload: {'details': {'b': 2, 'a': 1}, 'id': 'shared-order-3'},
    );
    expect(cloud.duplicate, isTrue);
    expect(cloud.id, lan.id);
    expect(await inbox.getReceived(), hasLength(1));
    final stored = await (await database.database).query(
      'sync_inbox', where: 'id = ?', whereArgs: [lan.id], limit: 1);
    expect(stored.single['remote_version'], 44);
  });

  test('cloud event with reused identity but changed payload is rejected', () async {
    const key = 'shared-event-identity-0002';
    await inbox.receive(
      sourceDeviceId: deviceId, pairingToken: pairingToken,
      entityType: 'order', entityId: 'shared-order-2', operation: 'upsert',
      idempotencyKey: key, payload: {'id': 'shared-order-2', 'total_paise': 900},
    );
    await expectLater(inbox.receiveCloud(
      sourceDeviceId: deviceId, sequenceId: 43,
      entityType: 'order', entityId: 'shared-order-2', operation: 'upsert',
      idempotencyKey: key,
      payload: {'id': 'shared-order-2', 'total_paise': 1200},
    ), throwsStateError);
    expect(await inbox.getReceived(), hasLength(1));
  });

  test('durably stores cloud delete and command events for explicit processor rejection', () async {
    const source = 'cccccccc-cccc-4ccc-8ccc-cccccccccccc';
    final deleted = await inbox.receiveCloud(
      sourceDeviceId: source, sequenceId: 21, entityType: 'order',
      entityId: 'deleted-order', operation: 'delete', payload: {'id': 'deleted-order'},
    );
    final command = await inbox.receiveCloud(
      sourceDeviceId: source, sequenceId: 22, entityType: 'order',
      entityId: 'command-order', operation: 'command', payload: {'id': 'command-order'},
    );
    expect(deleted.status, 'received');
    expect(command.status, 'received');
    expect(await inbox.getReceived(), hasLength(2));
  });

  test('catalogue snapshots recheck terminal credentials atomically', () async {
    final beforeRevoke = await inbox.getMenuCatalogueSnapshot(
      sourceDeviceId: deviceId,
      pairingToken: pairingToken,
    );
    expect(beforeRevoke, isNotNull);
    expect(beforeRevoke, contains('categories'));
    expect(beforeRevoke, contains('items'));

    final auth = AuthRepository(database);
    final owner = await auth.signIn(displayName: 'Owner', pin: '1234');
    await DeviceRepository(database).revokeTerminal(
      actor: owner,
      deviceId: deviceId,
    );
    final afterRevoke = await inbox.getMenuCatalogueSnapshot(
      sourceDeviceId: deviceId,
      pairingToken: pairingToken,
    );
    expect(afterRevoke, isNull);
  });

  test('validates retrieval limit and reports inbox counters', () async {
    await inbox.receive(sourceDeviceId: deviceId, pairingToken: pairingToken,
      entityType: 'payment', entityId: 'payment-1', operation: 'upsert',
      idempotencyKey: 'payment:terminal-1:1', payload: {'amount_paise': 500});
    await expectLater(inbox.getReceived(limit: 0), throwsArgumentError);
    expect(await inbox.getStats(), {'received': 1, 'processed': 0, 'rejected': 0});
  });
}
