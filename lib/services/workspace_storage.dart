import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import '../data/app_database.dart';
import '../data/auth_repository.dart';
import 'cloud_terminal_secure_store.dart';
import 'terminal_connection_settings.dart';

/// Preserve the original database for its enrolled restaurant. Other
/// restaurants have independent queues, users, inventory and order histories.
class WorkspaceStorage {
  static const _storage = FlutterSecureStorage();
  static const _original = 'pos.legacy.restaurant';
  static const _active = 'pos.active.restaurant';

  static Future<String?> activeRestaurant() => _storage.read(key: _active);

  static Future<String?> last(String user) =>
      _storage.read(key: 'pos.restaurant.$user');

  static Future<void> checkPairing(String id) async {
    final active = await _storage.read(key: _active);
    final device = await CloudTerminalSecureStore().readDeviceCredential();
    final bound = active ?? device?.restaurantId;
    if (bound != null && bound != id) {
      throw const AuthException('Switch restaurants before pairing this terminal.');
    }
    if (active == null) {
      await _storage.write(key: _original, value: id);
      await _storage.write(key: _active, value: id);
    }
  }

  static Future<void> restore() async {
    final active = await _storage.read(key: _active);
    final original = await _storage.read(key: _original);
    await AppDatabase.instance.useWorkspace(active == original ? null : active);
  }

  static Future<void> open(String id, String user) async {
    final store = CloudTerminalSecureStore();
    final device = await store.readDeviceCredential();
    final original = await _storage.read(key: _original) ?? device?.restaurantId ?? id;
    final active = await _storage.read(key: _active) ?? original;
    if (active != id && await TerminalConnectionSettings().read() != null) {
      throw const AuthException('Disconnect the paired LAN terminal before changing restaurants.');
    }
    await _storage.write(key: _original, value: original);
    if (device != null && device.restaurantId != id) {
      await store.clearDeviceCredential();
    }
    await AppDatabase.instance.useWorkspace(original == id ? null : id);
    await _storage.write(key: _active, value: id);
    await _storage.write(key: 'pos.restaurant.$user', value: id);
  }
}
