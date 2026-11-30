import 'package:flutter_test/flutter_test.dart';

import 'package:kushigrand_pos/data/app_database.dart';
import 'package:kushigrand_pos/data/sync_queue_repository.dart';
import 'package:kushigrand_pos/services/lan_sync_transport.dart';
import 'package:kushigrand_pos/services/terminal_background_sync.dart';
import 'package:kushigrand_pos/services/terminal_connection_settings.dart';

void main() {
  const config = TerminalConnectionConfig(
    masterUri: Uri(scheme: 'https', host: '192.168.1.10', port: 8765),
    deviceId: '0123456789abcdef0123456789abcdef',
    pairingToken: 'abcdefghijklmnopqrstuvwxyz0123456789',
    certificateFingerprint:
        'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa',
  );

  group('TerminalBackgroundSyncRunner', () {
    test('does not create a client when this installation is not paired', () async {
      var clientCreated = false;
      final result = await TerminalBackgroundSyncRunner.runOnce(
        loadConfig: () async => null,
        createQueue: () => SyncQueueRepository(AppDatabase.instance),
        createClient: (_) {
          clientCreated = true;
          return _FakeClient();
        },
      );

      expect(result, isTrue);
      expect(clientCreated, isFalse);
    });

    test('asks WorkManager to retry when the master is unreachable', () async {
      final client = _FakeClient(masterReachable: false);
      final result = await _run(client);

      expect(result, isFalse);
      expect(client.validateCalls, 0);
      expect(client.syncCalls, 0);
      expect(client.closed, isTrue);
    });

    test('does not send events when pairing credentials are rejected', () async {
      final client = _FakeClient(credentialsValid: false);
      final result = await _run(client);

      expect(result, isFalse);
      expect(client.syncCalls, 0);
      expect(client.closed, isTrue);
    });

    test('validates the master and sends the durable outbox batch', () async {
      final client = _FakeClient();
      final result = await _run(client);

      expect(result, isTrue);
      expect(client.validateCalls, 1);
      expect(client.syncCalls, 1);
      expect(client.closed, isTrue);
    });

    test('returns retry when configuration loading throws', () async {
      final result = await TerminalBackgroundSyncRunner.runOnce(
        loadConfig: () => Future<TerminalConnectionConfig?>.error(
          StateError('secure storage unavailable'),
        ),
        createQueue: () => SyncQueueRepository(AppDatabase.instance),
        createClient: (_) => _FakeClient(),
      );

      expect(result, isFalse);
    });
  });
}

Future<bool> _run(_FakeClient client) {
  return TerminalBackgroundSyncRunner.runOnce(
    loadConfig: () async => config,
    createQueue: () => SyncQueueRepository(AppDatabase.instance),
    createClient: (_) => client,
  );
}

class _FakeClient implements TerminalSyncClient {
  _FakeClient({
    this.masterReachable = true,
    this.credentialsValid = true,
  });

  final bool masterReachable;
  final bool credentialsValid;
  int validateCalls = 0;
  int syncCalls = 0;
  bool closed = false;

  @override
  Future<bool> checkMaster() async => masterReachable;

  @override
  Future<bool> validateCredentials() async {
    validateCalls++;
    return credentialsValid;
  }

  @override
  Future<Map<String, int>> syncPending({
    required SyncQueueRepository queue,
  }) async {
    syncCalls++;
    return {'sent': 1, 'duplicates': 0, 'failed': 0};
  }

  @override
  void close({bool force = false}) {
    closed = true;
  }
}
