import '../services/cloud_config.dart';
import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:supabase_flutter/supabase_flutter.dart' as sb;

import '../data/sync_inbox_processor.dart';
import 'workspace_storage.dart';

import '../data/app_database.dart';
import '../data/sync_queue_repository.dart';
import 'cloud_sync_reconciler.dart';
import 'cloud_pos_api_client.dart';
import 'cloud_terminal_secure_store.dart';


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
  final revision = ValueNotifier<int>(0);
  String? _loadedMenu;
  bool _queued = false;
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
    _loadedMenu = null;
    _queued = false;
    _timer?.cancel();
    _timer = null;
    WidgetsBinding.instance.removeObserver(this);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _foreground = state == AppLifecycleState.resumed;
    if (_foreground && _started) syncNow();
  }

  Future<int> _fillMenu(String restaurant, String device) async {
    final api = sb.Supabase.instance.client;
    final user = api.auth.currentUser?.id;
    final key = '$restaurant:$device:$user';
    if (user == null || _loadedMenu == key) return 0;
    Future<List<Map<String, dynamic>>> read(String table, String columns) async {
      final all = <Map<String, dynamic>>[];
      while (true) {
        final page = await api.from(table).select(columns)
            .eq('restaurant_id', restaurant).order('id')
            .range(all.length, all.length + 199)
            .timeout(const Duration(seconds: 15));
        all.addAll(page);
        if (page.length < 200) return all;
      }
    }
    const base = 'id,restaurant_id,sync_source_id,name,sort_order';
    final categories = await read('menu_categories', '$base,is_active');
    final items = await read('menu_items',
        '$base,category_id,description,price_paise,sku,is_available,is_vegetarian,tax_rate_basis_points,source_page,needs_review');
    if (!_started || api.auth.currentUser?.id != user ||
        await WorkspaceStorage.activeRestaurant() != restaurant) {
      return 0;
    }
    final count = await SyncInboxProcessor(AppDatabase.instance).fillMissingMenu(
        restaurantId: restaurant, categories: categories, items: items);
    if (_started) _loadedMenu = key;
    return count;
  }

  Future<void> syncNow() async {
    if (!_started || !_foreground) return;
    if (_busy) {
      _queued = true;
      return;
    }
    if (cloudUrl.isEmpty || cloudKey.isEmpty) return;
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
      if (credential == null) {
        _lastError = 'Cloud sync requires device enrollment or pairing.';
        return;
      }
      final active = await WorkspaceStorage.activeRestaurant();
      if (active != null && active != credential.restaurantId) {
        _lastError = 'Switch to the enrolled restaurant before syncing.';
        return;
      }
      client = CloudPosApiClient(
        supabaseUrl: Uri.parse(cloudUrl),
        publishableKey: cloudKey,
        deviceToken: credential.token,
        restaurantId: credential.restaurantId,
        deviceId: credential.deviceId,
      );
      // Authenticate and reconcile first. If the server has revoked this
      // terminal, do not claim outbound events from the durable queue.
      final inbound = await CloudSyncReconciler(AppDatabase.instance).pullAndApply(
        client: client,
        restaurantId: credential.restaurantId,
        deviceId: credential.deviceId,
      );
      if (inbound.processed > 0) revision.value++;
      try {
        final added = await _fillMenu(credential.restaurantId, credential.deviceId);
        if (added > 0) revision.value++;
      } catch (_) {
        // Snapshot failure must not prevent outbound delivery.
        _lastError = 'Menu download incomplete. Cloud sync will retry.';
      }
      _lastResult = await client.syncPending(
        SyncQueueRepository(AppDatabase.instance),
      );
      final rejected = inbound.rejected + _lastResult['rejected']!;
      if (rejected > 0) {
        _lastError = '$rejected cloud event(s) were rejected and need review.';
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
      if (_queued) {
        _queued = false;
        unawaited(syncNow());
      }
    }
  }
}
