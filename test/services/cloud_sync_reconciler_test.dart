import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:kushigrand_pos/data/app_database.dart';
import 'package:kushigrand_pos/services/cloud_sync_reconciler.dart';

void main() {
  late AppDatabase database;

  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  setUp(() async {
    database = AppDatabase(databasePath: inMemoryDatabasePath);
    await database.database;
  });

  tearDown(() async => database.close());

  test('cloud cursor never regresses when overlapping pulls finish out of order', () async {
    final db = await database.database;
    final first = await db.transaction((txn) =>
      CloudSyncReconciler.advanceCursor(txn, 'restaurant-1', 'device-1', 120));
    expect(first, 120);

    // A slower, older request finishes after the newer request.
    final stale = await db.transaction((txn) =>
      CloudSyncReconciler.advanceCursor(txn, 'restaurant-1', 'device-1', 80));
    expect(stale, 120);

    final latest = await db.transaction((txn) =>
      CloudSyncReconciler.advanceCursor(txn, 'restaurant-1', 'device-1', 160));
    expect(latest, 160);

    final rows = await db.query('cloud_sync_cursors',
      where: 'restaurant_id = ? AND device_id = ?',
      whereArgs: ['restaurant-1', 'device-1']);
    expect(rows.single['sequence_id'], 160);
  });

  test('rejects negative cloud cursor candidates', () async {
    final db = await database.database;
    await expectLater(
      db.transaction((txn) =>
        CloudSyncReconciler.advanceCursor(txn, 'restaurant-1', 'device-1', -1)),
      throwsArgumentError,
    );
    expect(await db.query('cloud_sync_cursors'), isEmpty);
  });
}
