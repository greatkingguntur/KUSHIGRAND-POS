import 'dart:ui';

import 'package:flutter/widgets.dart';
import 'package:workmanager/workmanager.dart';

import '../data/app_database.dart';
import '../data/sync_queue_repository.dart';
import 'database_maintenance_lock.dart';
import 'lan_sync_transport.dart';
import 'terminal_connection_settings.dart';

const String terminalBackgroundSyncTask = 'kushigrand.terminal.sync';
const String terminalBackgroundSyncUniqueName = 'kushigrand-terminal-sync-v1';

/// WorkManager starts this top-level entry point in a separate Flutter isolate.
@pragma('vm:entry-point')
void terminalBackgroundCallbackDispatcher() {
  Workmanager().executeTask((task, inputData) async {
    if (task != terminalBackgroundSyncTask) return true;
    WidgetsFlutterBinding.ensureInitialized();
    DartPluginRegistrant.ensureInitialized();
    final maintenanceLock =
        await DatabaseMaintenanceLock.forApplicationDatabase();
    return maintenanceLock.synchronized(
      () => TerminalBackgroundSyncRunner.runOnce(
        loadConfig: () => TerminalConnectionSettings().read(),
        createQueue: () => SyncQueueRepository(AppDatabase.instance),
        createClient: (config) => LanSyncClient(
          masterUri: config.masterUri,
          deviceId: config.deviceId,
          pairingToken: config.pairingToken,
          certificateFingerprint: config.certificateFingerprint,
        ),
      ),
    );
  });
}

typedef TerminalBackgroundConfigLoader =
    Future<TerminalConnectionConfig?> Function();
typedef TerminalBackgroundQueueFactory = SyncQueueRepository Function();
typedef TerminalBackgroundClientFactory =
    TerminalSyncClient Function(TerminalConnectionConfig config);

/// Small injectable runner so worker decisions can be tested without Android.
class TerminalBackgroundSyncRunner {
  static Future<bool> runOnce({
    required TerminalBackgroundConfigLoader loadConfig,
    required TerminalBackgroundQueueFactory createQueue,
    required TerminalBackgroundClientFactory createClient,
  }) async {
    try {
      final config = await loadConfig();
      // A master or unpaired installation has nothing to deliver.
      if (config == null) return true;

      final client = createClient(config);
      try {
        if (!await client.checkMaster()) return false;
        if (!await client.validateCredentials()) return false;
        // syncPending persists acknowledgements/retries in the local SQLite
        // outbox. The periodic worker is safe to repeat after process death.
        await client.syncPending(queue: createQueue(), batchSize: 20);
        if (client is LanSyncClient) {
          await client.syncMenuCatalogueSnapshot(database: AppDatabase.instance);
          await client.syncMenuCustomizationSnapshot(database: AppDatabase.instance);
          await client.syncIngredientRecipeSnapshot(database: AppDatabase.instance);
        }
        return true;
      } finally {
        client.close(force: true);
      }
    } catch (_) {
      // Ask WorkManager to retry transient setup, storage or network failures.
      return false;
    }
  }
}

/// Android WorkManager scheduler. Android enforces a 15-minute minimum for
/// periodic work; actual execution time is controlled by OS/battery policy.
class TerminalBackgroundSyncScheduler {
  TerminalBackgroundSyncScheduler._();

  static final TerminalBackgroundSyncScheduler instance =
      TerminalBackgroundSyncScheduler._();

  bool _initialized = false;

  Future<void> initialize() async {
    if (_initialized) return;
    await Workmanager().initialize(
      terminalBackgroundCallbackDispatcher,
    );
    _initialized = true;
  }

  Future<void> schedule() async {
    await initialize();
    await Workmanager().registerPeriodicTask(
      terminalBackgroundSyncUniqueName,
      terminalBackgroundSyncTask,
      frequency: const Duration(minutes: 15),
      constraints: Constraints(networkType: NetworkType.connected),
      existingWorkPolicy: ExistingPeriodicWorkPolicy.update,
      backoffPolicy: BackoffPolicy.exponential,
      backoffPolicyDelay: const Duration(minutes: 1),
      tag: terminalBackgroundSyncUniqueName,
    );
    // A one-off catch-up is queued on pairing/app startup; the periodic task
    // remains the durable fallback after the app process exits.
    await Workmanager().registerOneOffTask(
      '$terminalBackgroundSyncUniqueName-initial',
      terminalBackgroundSyncTask,
      constraints: Constraints(networkType: NetworkType.connected),
      existingWorkPolicy: ExistingWorkPolicy.keep,
      backoffPolicy: BackoffPolicy.exponential,
      backoffPolicyDelay: const Duration(minutes: 1),
      tag: terminalBackgroundSyncUniqueName,
    );
  }

  Future<void> ensureScheduledIfPaired() async {
    await initialize();
    final config = await TerminalConnectionSettings().read();
    if (config == null) {
      await cancel();
      return;
    }
    await schedule();
  }

  Future<void> cancel() async {
    await initialize();
    // Cancel periodic and initial catch-up work by tag as well as unique name.
    // This also requests cancellation of a worker that is currently running.
    await Workmanager().cancelByTag(terminalBackgroundSyncUniqueName);
    await Workmanager().cancelByUniqueName(
      '$terminalBackgroundSyncUniqueName-initial',
    );
    await Workmanager().cancelByUniqueName(terminalBackgroundSyncUniqueName);
  }
}
