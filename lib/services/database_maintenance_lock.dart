import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:sqflite/sqflite.dart';

/// Cross-isolate/process exclusive lock for operations that replace or mutate
/// the device-local SQLite database while background sync may be running.
class DatabaseMaintenanceLock {
  DatabaseMaintenanceLock({required File lockFile}) : _lockFile = lockFile;

  final File _lockFile;

  static Future<DatabaseMaintenanceLock> forApplicationDatabase() async {
    final databaseDirectory = await getDatabasesPath();
    return DatabaseMaintenanceLock(
      lockFile: File(p.join(databaseDirectory, '.kushigrand-maintenance.lock')),
    );
  }

  Future<T> synchronized<T>(Future<T> Function() action) async {
    await _lockFile.parent.create(recursive: true);
    final handle = await _lockFile.open(mode: FileMode.append);
    await handle.lock(FileLock.exclusive);
    try {
      return await action();
    } finally {
      await handle.unlock();
      await handle.close();
    }
  }
}
