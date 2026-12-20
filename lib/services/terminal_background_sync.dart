import 'workspace_storage.dart';
import 'dart:ui';

import 'package:flutter/widgets.dart';
import 'package:workmanager/workmanager.dart';

import '../data/app_database.dart';
import '../data/sync_queue_repository.dart';
import 'cloud_pos_api_client.dart';
import 'cloud_sync_reconciler.dart';
import 'cloud_terminal_secure_store.dart';
import 'database_maintenance_lock.dart';
import 'lan_sync_transport.dart';
import 'terminal_connection_settings.dart';

const String terminalBackgroundSyncTask = 'kushigrand.terminal.sync';
const String terminalBackgroundSyncUniqueName = 'kushigrand-terminal-sync-v1';
const _cloudSyncUrl = String.fromEnvironment('SUPABASE_URL');
const _cloudSyncKey = String.fromEnvironment('SUPABASE_PUBLISHABLE_KEY');

/// WorkManager starts this top-level entry point in a separate Flutter isolate.
@pragma('vm:entry-point')
void terminalBackgroundCallbackDispatcher() {
  Workmanager().executeTask((task, inputData) async {
    if (task != terminalBackgroundSyncTask) return true;
    WidgetsFlutterBinding.ensureInitialized();
    DartPluginRegistrant.ensureInitialized();
    final maintenanceLock =
        await DatabaseMaintenanceLock.forApplicationDatabase();
    return maintenanceLock.synchronized(() async {
      var succeeded = true;
      await WorkspaceStorage.restore();
      final lanConfig = await TerminalConnectionSettings().read();
      if (lanConfig != null) {
        final lanSucceeded = await TerminalBackgroundSyncRunner.runOnce(
          loadConfig: () async => lanConfig,
          createQueue: () => SyncQueueRepository(AppDatabase.instance),
          createClient: (config) => LanSyncClient(
            masterUri: config.masterUri,
            deviceId: config.deviceId,
            pairingToken: config.pairingToken,
            certificateFingerprint: config.certificateFingerprint,
          ),
        );
        succeeded = succeeded && lanSucceeded;
      }

      final cloudSucceeded = await CloudBackgroundSyncRunner.runOnce(
        loadCredential: () => CloudTerminalSecureStore().readDeviceCredential(),
        createQueue: () => SyncQueueRepository(AppDatabase.instance),
        createClient: (credential) => CloudPosApiClient(
          supabaseUrl: Uri.parse(_cloudSyncUrl),
          publishableKey: _cloudSyncKey,
          deviceToken: credential.token,
          restaurantId: credential.restaurantId,
          deviceId: credential.deviceId,
        ),
        reconcile: (client, credential) =>
            CloudSyncReconciler(AppDatabase.instance).pullAndApply(
          client: client,
          restaurantId: credential.restaurantId,
          deviceId: credential.deviceId,
        ),
      );
      return succeeded && cloudSucceeded;
    });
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
      return false;
    }
  }
}

typedef CloudBackgroundCredentialLoader =
    Future<StoredCloudDeviceCredential?> Function();
typedef CloudBackgroundClientFactory =
    CloudPosApiClient Function(StoredCloudDeviceCredential credential);
typedef CloudBackgroundReconciler =
    Future<CloudReconcileResult> Function(
      CloudPosApiClient client,
      StoredCloudDeviceCredential credential,
    );

/// Delivers the durable cloud outbox and reconciles inbound changes while the
/// app is backgrounded. Credentials are read only from encrypted storage.
class CloudBackgroundSyncRunner {
  static Future<bool> runOnce({
    required CloudBackgroundCredentialLoader loadCredential,
    required TerminalBackgroundQueueFactory createQueue,
    required CloudBackgroundClientFactory createClient,
    required CloudBackgroundReconciler reconcile,
  }) async {
    if (_cloudSyncUrl.isEmpty || _cloudSyncKey.isEmpty) return true;
    CloudPosApiClient? client;
    final secureStore = CloudTerminalSecureStore();
    try {
      if (await secureStore.isDeviceCredentialBlocked()) return true;
      final credential = await loadCredential();
      if (credential == null) return true;
      client = createClient(credential);
      // Validate cloud access before claiming outbox records. A revoked device
      // must not burn delivery attempts for otherwise valid local operations.
      await reconcile(client, credential);
      await client.syncPending(createQueue());
      // Rejected domain events are durably recorded for operator review;
      // retrying the same feed cannot repair them and would waste battery.
      return true;
    } on CloudPosApiException catch (error) {
      if (error.isPermanentAccessFailure) {
        await secureStore.markDeviceCredentialBlocked(error.errorCode);
        // WorkManager should not retry a permanent authorization failure.
        // The periodic task will remain idle until credentials are replaced.
        return true;
      }
      return false;
    } catch (_) {
      return false;
    } finally {
      client?.close(force: true);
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
    await Workmanager().initialize(terminalBackgroundCallbackDispatcher);
    _initialized = true;
    // Re-establish durable work after every app launch, including cloud-only
    // paired terminals. A missing credential keeps standalone Master installs idle.
    await _scheduleIfConfigured();
  }

  Future<void> _scheduleIfConfigured() async {
    final lanConfig = await TerminalConnectionSettings().read();
    final cloudCredential =
        await CloudTerminalSecureStore().readDeviceCredential();
    if (lanConfig == null && cloudCredential == null) {
      await cancel();
      return;
    }
    await _registerWork();
  }

  Future<void> schedule() async {
    await initialize();
    await _registerWork();
  }

  Future<void> _registerWork() async {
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
    await _scheduleIfConfigured();
  }

  Future<void> cancel() async {
    await Workmanager().cancelByTag(terminalBackgroundSyncUniqueName);
    await Workmanager().cancelByUniqueName(
      '$terminalBackgroundSyncUniqueName-initial',
    );
    await Workmanager().cancelByUniqueName(terminalBackgroundSyncUniqueName);
  }
}
