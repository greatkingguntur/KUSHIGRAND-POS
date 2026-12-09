import 'dart:async';

import 'package:flutter/widgets.dart';

import '../data/app_database.dart';
import '../data/sync_queue_repository.dart';
import 'cloud_sync_reconciler.dart';
import 'cloud_pos_api_client.dart';
import 'cloud_terminal_secure_store.dart';

const _cloudSyncUrl = String.fromEnvironment('SUPABASE_URL');
const _cloudSyncKey = String.fromEnvironment('SUPABASE_PUBLISHABLE_KEY');

/// Foreground cloud outbox delivery for every enrolled POS terminal.
///
/// Cloud delivery is additive: the existing LAN sync runtime remains intact.
/// A missing cloud credential or missing build configuration is a no-op.
/// Outbound delivery and inbound durable-inbox reconciliation run alongside
/// the existing LAN runtime; conflicts remain visible in the local inbox.
class CloudSyncRuntime with WidgetsBindingObserver {
  CloudSyncRuntime._();

  static final CloudSyncRuntime instance = CloudSyncRuntime._();

  final CloudTerminalSecureStore _secureStore = CloudTerminalSecureStore();
  Timer? _timer;
  bool _started = false;
  bool _busy = false;
  bool _foreground = true;
  String? _lastError;
  DateTime? _lastAttemptAt;
  Map<String, int> _lastResult = const {
    'accepted': 0,
    'duplicates': 0,
    'rejected': 0,
  };

  bool get isRunning => _started;
  bool get isBusy => _busy;
  String? get lastError => _lastError;
  DateTime? get lastAttemptAt => _lastAttemptAt;
  Map<String, int> get lastResult => Map.unmodifiable(_lastResult);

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

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _foreground = state == AppLifecycleState.resumed;
    if (_foreground && _started) syncNow();
  }

  Future<void> syncNow() async {
    if (_busy || !_started || !_foreground) return;
    if (_cloudSyncUrl.isEmpty || _cloudSyncKey.isEmpty) return;
    _busy = true;
    _lastAttemptAt = DateTime.now();
    _lastError = null;
    CloudPosApiClient? client;
    try {
      final blockedReason = await _secureStore.readDeviceCredentialBlockReason();
      if (blockedReason != null) {
        _lastError = 'Cloud terminal access is blocked ($blockedReason). Restore access or re-enroll this terminal.';
        return;
      }
      final credential = await _secureStore.readDeviceCredential();
      if (credential == null) return;
      client = CloudPosApiClient(
        supabaseUrl: Uri.parse(_cloudSyncUrl),
        publishableKey: _cloudSyncKey,
        deviceToken: credential.token,
        restaurantId: credential.restaurantId,
        deviceId: credential.deviceId,
      );
      // Authenticate and reconcile first. If the server has revoked this
      // terminal, do not claim outbound events from the durable queue.
      await CloudSyncReconciler(AppDatabase.instance).pullAndApply(
        client: client,
        restaurantId: credential.restaurantId,
        deviceId: credential.deviceId,
      );
      _lastResult = await client.syncPending(
        SyncQueueRepository(AppDatabase.instance),
      );
      if (_lastResult['rejected']! > 0) {
        _lastError = '${_lastResult['rejected']} cloud event(s) were rejected and need review.';
      }
    } on CloudPosApiException catch (error) {
      if (error.isPermanentAccessFailure) {
        await _secureStore.markDeviceCredentialBlocked(error.errorCode);
        _lastError = 'Cloud terminal access was denied (${error.errorCode}). Restore device access or re-enroll this terminal.';
      } else {
        _lastError = error.toString();
      }
    } catch (error) {
      _lastError = error.toString();
    } finally {
      client?.close(force: true);
      _busy = false;
    }
  }
}
