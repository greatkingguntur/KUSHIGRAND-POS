import 'package:flutter_test/flutter_test.dart';
import 'package:kushigrand_pos/services/cloud_terminal_secure_store.dart';

class MemoryCloudSecureStore implements CloudSecureKeyValueStore {
  final values = <String, String>{};

  @override
  Future<String?> read(String key) async => values[key];

  @override
  Future<void> write(String key, String value) async {
    values[key] = value;
  }

  @override
  Future<void> delete(String key) async {
    values.remove(key);
  }
}

void main() {
  const userId = '11111111-1111-4111-8111-111111111111';
  const restaurantId = '22222222-2222-4222-8222-222222222222';
  const deviceId = '33333333-3333-4333-8333-333333333333';
  final token = List.filled(64, 'a').join();

  group('CloudTerminalSecureStore', () {
    late MemoryCloudSecureStore memory;
    late CloudTerminalSecureStore store;

    setUp(() {
      memory = MemoryCloudSecureStore();
      store = CloudTerminalSecureStore(store: memory);
    });

    test('stores and restores owner refresh credentials', () async {
      await store.saveOwnerCredentials(
        refreshToken: 'refresh-token-secret',
        userId: userId,
        email: 'OWNER@example.com',
      );

      final restored = await store.readOwnerCredentials();
      expect(restored?.refreshToken, 'refresh-token-secret');
      expect(restored?.userId, userId);
      expect(restored?.email, 'owner@example.com');
    });

    test('stores and restores a device credential once issued', () async {
      await store.saveDeviceCredential(
        restaurantId: restaurantId,
        deviceId: deviceId,
        token: token,
        tokenVersion: 3,
      );

      final restored = await store.readDeviceCredential();
      expect(restored?.restaurantId, restaurantId);
      expect(restored?.deviceId, deviceId);
      expect(restored?.token, token);
      expect(restored?.tokenVersion, 3);
    });

    test('rejects short device tokens and invalid identifiers', () async {
      await expectLater(
        store.saveDeviceCredential(
          restaurantId: restaurantId,
          deviceId: deviceId,
          token: 'too-short',
          tokenVersion: 1,
        ),
        throwsArgumentError,
      );
      await expectLater(
        store.saveOwnerCredentials(
          refreshToken: 'refresh',
          userId: 'not-a-uuid',
          email: 'owner@example.com',
        ),
        throwsArgumentError,
      );
    });

    test('clears malformed stored device data instead of using it', () async {
      memory.values['funtastik.cloud.device.credential.v1'] = '{"version":1}';

      expect(await store.readDeviceCredential(), isNull);
      expect(
        memory.values.containsKey('funtastik.cloud.device.credential.v1'),
        isFalse,
      );
    });

    test('persists permanent cloud access denial until a new credential is saved', () async {
      await store.markDeviceCredentialBlocked('invalid_device_credential');

      final restoredStore = CloudTerminalSecureStore(store: memory);
      expect(await restoredStore.isDeviceCredentialBlocked(), isTrue);
      expect(await restoredStore.readDeviceCredentialBlockReason(),
          'invalid_device_credential');

      await restoredStore.saveDeviceCredential(
        restaurantId: restaurantId,
        deviceId: deviceId,
        token: token,
        tokenVersion: 4,
      );

      expect(await restoredStore.isDeviceCredentialBlocked(), isFalse);
    });

    test('clearing local device credential also clears blocked state', () async {
      await store.markDeviceCredentialBlocked('active_device_required');
      await store.clearDeviceCredential();
      expect(await store.isDeviceCredentialBlocked(), isFalse);
    });

    test('clears owner and device credentials on disconnect', () async {
      await store.saveOwnerCredentials(
        refreshToken: 'refresh-token-secret',
        userId: userId,
        email: 'owner@example.com',
      );
      await store.saveDeviceCredential(
        restaurantId: restaurantId,
        deviceId: deviceId,
        token: token,
        tokenVersion: 1,
      );

      await store.clearAll();

      expect(await store.readOwnerCredentials(), isNull);
      expect(await store.readDeviceCredential(), isNull);
    });
  });
}
