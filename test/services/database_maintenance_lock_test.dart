import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import 'package:kushigrand_pos/services/database_maintenance_lock.dart';

void main() {
  late Directory directory;

  setUp(() async {
    directory = await Directory.systemTemp.createTemp('kushigrand-lock-test-');
  });

  tearDown(() async {
    if (await directory.exists()) {
      await directory.delete(recursive: true);
    }
  });

  test('serializes independent handles to the same maintenance lock', () async {
    final lockFile = File('${directory.path}/maintenance.lock');
    final firstLock = DatabaseMaintenanceLock(lockFile: lockFile);
    final secondLock = DatabaseMaintenanceLock(lockFile: lockFile);
    final firstAcquired = Completer<void>();
    final releaseFirst = Completer<void>();
    var secondAcquired = false;

    final first = firstLock.synchronized(() async {
      firstAcquired.complete();
      await releaseFirst.future;
    });
    await firstAcquired.future;

    final second = secondLock.synchronized(() async {
      secondAcquired = true;
    });

    await Future<void>.delayed(const Duration(milliseconds: 50));
    expect(secondAcquired, isFalse);

    releaseFirst.complete();
    await Future.wait([first, second]);
    expect(secondAcquired, isTrue);
  });

  test('releases the lock when the protected operation throws', () async {
    final lockFile = File('${directory.path}/maintenance.lock');
    final firstLock = DatabaseMaintenanceLock(lockFile: lockFile);
    final secondLock = DatabaseMaintenanceLock(lockFile: lockFile);

    await expectLater(
      firstLock.synchronized<void>(() async {
        throw StateError('simulated restore failure');
      }),
      throwsA(isA<StateError>()),
    );

    var acquired = false;
    await secondLock.synchronized(() async {
      acquired = true;
    });
    expect(acquired, isTrue);
  });
}
