import 'dart:async';
import 'dart:io';
import 'dart:isolate';

import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:kushigrand_pos/services/database_maintenance_lock.dart';

void main() {
  late Directory directory;

  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  setUp(() async {
    directory = await Directory.systemTemp.createTemp('kushigrand-lock-test-');
  });

  tearDown(() async {
    if (await directory.exists()) {
      await directory.delete(recursive: true);
    }
  });

  test('serializes independent Dart isolates using the same SQLite lock',
      () async {
    final lockPath = '${directory.path}/maintenance.db';
    final firstEvents = ReceivePort();
    final secondEvents = ReceivePort();
    final firstControl = Completer<SendPort>();
    final firstAcquired = Completer<void>();
    final secondAcquired = Completer<void>();

    firstEvents.listen((message) {
      if (message is SendPort && !firstControl.isCompleted) {
        firstControl.complete(message);
      } else if (message == 'first-acquired' &&
          !firstAcquired.isCompleted) {
        firstAcquired.complete();
      }
    });
    secondEvents.listen((message) {
      if (message == 'second-acquired' && !secondAcquired.isCompleted) {
        secondAcquired.complete();
      }
    });

    final firstIsolate = await Isolate.spawn(
      _holdMaintenanceLock,
      [lockPath, firstEvents.sendPort],
    );
    Isolate? secondIsolate;
    try {
      await firstAcquired.future.timeout(const Duration(seconds: 10));
      secondIsolate = await Isolate.spawn(
        _acquireMaintenanceLock,
        [lockPath, secondEvents.sendPort],
      );

      await Future<void>.delayed(const Duration(milliseconds: 100));
      expect(secondAcquired.isCompleted, isFalse);

      (await firstControl.future).send('release');
      await secondAcquired.future.timeout(const Duration(seconds: 10));
    } finally {
      firstIsolate.kill(priority: Isolate.immediate);
      secondIsolate?.kill(priority: Isolate.immediate);
      firstEvents.close();
      secondEvents.close();
    }
  });

  test('releases the transaction lock when the protected operation throws',
      () async {
    final lockFile = File('${directory.path}/maintenance.db');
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

Future<void> _holdMaintenanceLock(List<Object?> args) async {
  sqfliteFfiInit();
  databaseFactory = databaseFactoryFfi;
  final lockPath = args[0] as String;
  final sendPort = args[1] as SendPort;
  final releasePort = ReceivePort();
  sendPort.send(releasePort.sendPort);

  final lock = DatabaseMaintenanceLock(lockFile: File(lockPath));
  await lock.synchronized(() async {
    sendPort.send('first-acquired');
    await releasePort.first;
  });
  releasePort.close();
}

Future<void> _acquireMaintenanceLock(List<Object?> args) async {
  sqfliteFfiInit();
  databaseFactory = databaseFactoryFfi;
  final lockPath = args[0] as String;
  final sendPort = args[1] as SendPort;
  final lock = DatabaseMaintenanceLock(lockFile: File(lockPath));
  await lock.synchronized(() async {
    sendPort.send('second-acquired');
  });
}
