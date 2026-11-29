import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:kushigrand_pos/data/app_database.dart';
import 'package:kushigrand_pos/data/auth_repository.dart';
import 'package:kushigrand_pos/data/device_repository.dart';
import 'package:kushigrand_pos/data/order_repository.dart';
import 'package:kushigrand_pos/data/menu_repository.dart';
import 'package:kushigrand_pos/data/sync_inbox_repository.dart';
import 'package:kushigrand_pos/data/sync_queue_repository.dart';
import 'package:kushigrand_pos/services/lan_sync_transport.dart';

void main() {
  late Directory databaseDirectory;
  late AppDatabase masterDb;
  late AppDatabase terminalDb;
  late SyncInboxRepository inbox;
  late SyncQueueRepository queue;
  late String deviceId;
  late String token;
  LanSyncServer? server;
  late Uri masterUri;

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
    final itemId = await MenuRepository(terminalDb).saveMenuItem(
      actor: terminalOwner, name: 'Tea', pricePaise: 10000,
      taxRateBasisPoints: 500, isVegetarian: true);
    await OrderRepository(terminalDb).createOrder(
      actor: terminalOwner, idempotencyKey: 'lan-test-order',
      orderType: 'takeaway',
      lines: [OrderLineInput(menuItemId: itemId, quantityMilli: 1000)]);
    server = LanSyncServer(inbox);
    masterUri = await server!.start(
      bindAddress: InternetAddress.loopbackIPv4, port: 0);
  });

  tearDown(() async {
    await server?.stop();
    await masterDb.close();
    await terminalDb.close();
    await databaseDirectory.delete(recursive: true);
  });

  test('health endpoint confirms protocol compatibility', () async {
    final client = LanSyncClient(masterUri: masterUri,
      deviceId: deviceId, pairingToken: token);
    expect(await client.checkMaster(), isTrue);
    client.close(force: true);
  });

  test('transfers outbox event and acknowledges only after inbox receipt', () async {
    final client = LanSyncClient(masterUri: masterUri,
      deviceId: deviceId, pairingToken: token);
    final result = await client.syncPending(queue: queue);
    expect(result, {'sent': 1, 'duplicates': 0, 'failed': 0});
    expect((await queue.getStats())['synced'], 1);
    expect(await inbox.getReceived(), hasLength(1));
    client.close(force: true);
  });

  test('invalid pairing credential leaves event unacknowledged for retry', () async {
    final client = LanSyncClient(masterUri: masterUri,
      deviceId: deviceId, pairingToken: 'invalid-token');
    final result = await client.syncPending(queue: queue);
    expect(result['sent'], 0);
    expect(result['failed'], 1);
    expect((await queue.getStats())['pending'], 1);
    expect(await inbox.getReceived(), isEmpty);
    client.close(force: true);
  });
}
