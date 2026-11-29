import 'dart:io';

import '../data/app_database.dart';
import '../data/sync_inbox_processor.dart';
import '../data/sync_inbox_repository.dart';
import 'lan_sync_transport.dart';
import 'master_tls_identity.dart';

/// Process-wide owner-started master listener. The listener remains active
/// while the app process is alive, even when the Settings page is not visible.
class MasterSyncRuntime {
  MasterSyncRuntime._();

  static final MasterSyncRuntime instance = MasterSyncRuntime._();
  LanSyncServer? _server;
  List<String> _addresses = const [];
  String? _certificateFingerprint;
  final MasterTlsIdentityStore _identityStore = MasterTlsIdentityStore();

  bool get isRunning => _server?.isRunning ?? false;
  int? get port => _server?.port;
  List<String> get addresses => List.unmodifiable(_addresses);
  String? get certificateFingerprint => _certificateFingerprint;

  Future<List<String>> start({int port = 8765}) async {
    if (isRunning) return addresses;
    final inbox = SyncInboxRepository(AppDatabase.instance);
    final processor = SyncInboxProcessor(AppDatabase.instance);
    final identity = await _identityStore.loadOrCreate();
    final server = LanSyncServer(inbox, tlsIdentity: identity, processor: processor);
    await server.start(port: port);
    _server = server;
    _certificateFingerprint = identity.fingerprint;
    final interfaces = await NetworkInterface.list(
      type: InternetAddressType.IPv4,
      includeLoopback: false,
      includeLinkLocal: false,
    );
    _addresses = interfaces
      .expand((interface) => interface.addresses)
      .where((address) => !address.isLoopback && !address.isLinkLocal)
      .map((address) => address.address)
      .toSet()
      .toList()..sort();
    if (_addresses.isEmpty) {
      await stop();
      throw StateError('No active Wi-Fi or LAN IPv4 address was found. Connect this tablet to the restaurant network and try again.');
    }
    return addresses;
  }

  Future<void> stop() async {
    final server = _server;
    _server = null;
    _addresses = const [];
    _certificateFingerprint = null;
    await server?.stop();
  }
}