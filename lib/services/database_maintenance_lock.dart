import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:sqflite/sqflite.dart';

/// Cross-isolate/process lock for operations that replace or mutate the
/// device-local database while background sync may be running.
///
/// SQLite transactions serialize independent connections even when they are
/// opened by different Dart isolates in the same Android process.
class DatabaseMaintenanceLock {
  DatabaseMaintenanceLock({required File lockFile}) : _lockFile = lockFile;

  final File _lockFile;

  static Future<DatabaseMaintenanceLock> forApplicationDatabase() async {
    final databaseDirectory = await getDatabasesPath();
    return DatabaseMaintenanceLock(
      lockFile: File(p.join(databaseDirectory, '.kushigrand-maintenance.db')),
    );
  }

  Future<T> synchronized<T>(Future<T> Function() action) async {
    await _lockFile.parent.create(recursive: true);
    final lockDatabase = await openDatabase(
      _lockFile.path,
      version: 1,
      singleInstance: false,
      onConfigure: (db) async {
        await db.execute('PRAGMA busy_timeout = 60000');
      },
      onCreate: (db, version) async {
        await db.execute('''
          CREATE TABLE maintenance_lock (
            id INTEGER PRIMARY KEY CHECK (id = 1),
            lock_value INTEGER NOT NULL DEFAULT 0
          )
        ''');
        await db.insert('maintenance_lock', {'id': 1, 'lock_value': 0});
      },
    );
    try {
      var retryDelay = const Duration(milliseconds: 25);
      final waitStarted = DateTime.now();
      while (true) {
        var actionStarted = false;
        try {
          return await lockDatabase.transaction<T>((txn) async {
            // Force a write reservation; it is held until this transaction ends.
            await txn.rawUpdate(
              'UPDATE maintenance_lock '
              'SET lock_value = lock_value + 1 WHERE id = 1',
            );
            actionStarted = true;
            return await action();
          });
        } on DatabaseException catch (error) {
          final message = error.toString().toLowerCase();
          final isBusy = message.contains('database is locked') ||
              message.contains('sqlite_busy');
          if (actionStarted ||
              !isBusy ||
              DateTime.now().difference(waitStarted) >
                  const Duration(minutes: 2)) {
            rethrow;
          }
          await Future<void>.delayed(retryDelay);
          if (retryDelay.inMilliseconds < 500) {
            final nextDelay = retryDelay.inMilliseconds * 2;
            retryDelay = Duration(
              milliseconds: nextDelay > 500 ? 500 : nextDelay,
            );
          }
        }
      }
    } finally {
      await lockDatabase.close();
    }
  }
}
