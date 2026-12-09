import 'dart:async';

import 'package:flutter/widgets.dart';

import '../data/app_database.dart';
import '../data/sync_queue_repository.dart';
import 'lan_sync_transport.dart';
import 'terminal_connection_settings.dart';

/// Foreground-only terminal delivery. The durable SQLite outbox remains the
/// source of truth; missed timer ticks are harmless because leases and
/// idempotency keys make every subsequent run safe to repeat.
class TerminalSyncRuntime extends ChangeNotifier with WidgetsBindingObserver {
  TerminalSyncRuntime._();

  static final TerminalSyncRuntime instance = TerminalSyncRuntime._();

  final TerminalConnectionSettings _settings = TerminalConnectionSettings();
  Timer? _timer;
  bool _started = false;
  bool _busy = false;
  Completer<void>? _idleCompleter;
  bool _paired = false;
  bool _masterReachable = false;
  bool _foreground = true;
  String? _lastError;
  DateTime? _lastAttemptAt;
  Map<String, int> _queueStats = const {
    'pending': 0,
    'in_progress': 0,
    'synced': 0,
    'failed': 0,
  };

  bool get isBusy => _busy;
  bool get isPaired => _paired;
  bool get masterReachable => _masterReachable;
  String? get lastError => _lastError;
  DateTime? get lastAttemptAt => _lastAttemptAt;
  Map<String, int> get queueStats => Map.unmodifiable(_queueStats);

  void start() {
    if (_started) return;
    _started = true;
    WidgetsBinding.instance.addObserver(this);
    _timer = Timer.periodic(const Duration(seconds: 30), (_) {
      if (_foreground) syncNow();
    });
    syncNow();
  }

  void stop() {
    if (!_started) return;
    _started = false;
    _timer?.cancel();
    _timer = null;
    WidgetsBinding.instance.removeObserver(this);
  }

  /// Stops new foreground sync attempts and waits for an in-flight attempt
  /// to finish before a controlled database replacement.
  Future<void> stopAndWait() async {
    stop();
    final inFlight = _idleCompleter;
    if (inFlight != null) await inFlight.future;
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _foreground = state == AppLifecycleState.resumed;
    if (_foreground && _started) syncNow();
  }

  Future<void> syncNow() async {
    if (_busy) return;
    _busy = true;
    _idleCompleter = Completer<void>();
    _lastAttemptAt = DateTime.now();
    _lastError = null;
    notifyListeners();

    final queue = SyncQueueRepository(AppDatabase.instance);
    LanSyncClient? client;
    try {
      final config = await _settings.read();
      _paired = config != null;
      if (config == null) {
        _masterReachable = false;
        _queueStats = await queue.getStats();
        return;
      }

      client = LanSyncClient(
        masterUri: config.masterUri,
        deviceId: config.deviceId,
        pairingToken: config.pairingToken,
        certificateFingerprint: config.certificateFingerprint,
      );
      _masterReachable = await client.checkMaster();
      if (!_masterReachable) {
        _lastError = 'Master tablet is not reachable on this network.';
        _queueStats = await queue.getStats();
        return;
      }

      final result = await client.syncPending(queue: queue);
      // Fetch the authoritative catalogue before SKU-linked kitchen routes,
      // modifiers and recipes so those snapshots can resolve menu rows.
      await client.syncMenuCatalogueSnapshot(database: AppDatabase.instance);
      // Pull the master-owned menu modifier catalogue after delivering local
      // events, so every paired terminal uses the same active sizes/add-ons.
      await client.syncKitchenStationSnapshot(database: AppDatabase.instance);
      await client.syncMenuCustomizationSnapshot(database: AppDatabase.instance);
      await client.syncIngredientRecipeSnapshot(database: AppDatabase.instance);
      _queueStats = await queue.getStats();
      if (result['failed']! > 0) {
        _lastError = '${result['failed']} event(s) could not be delivered. Check failed events before relying on consolidated data.';
      }
    } catch (error) {
      _masterReachable = false;
      _lastError = error.toString();
      try {
        _queueStats = await queue.getStats();
      } catch (_) {
        // Preserve the connection error; queue diagnostics are best-effort.
      }
    } finally {
      client?.close(force: true);
      _busy = false;
      notifyListeners();
      final idle = _idleCompleter;
      _idleCompleter = null;
      if (idle != null && !idle.isCompleted) idle.complete();
    }
  }
}
