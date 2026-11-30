import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:sqflite/sqflite.dart';

import '../data/app_database.dart';

class DatabaseBackupValidation {
  const DatabaseBackupValidation({
    required this.isValid,
    required this.schemaVersion,
    this.error,
  });

  final bool isValid;
  final int? schemaVersion;
  final String? error;
}

/// Creates consistent SQLite snapshots and restores only verified snapshots.
///
/// The caller must provide an app-private directory. These files contain
/// restaurant and customer data and must not be placed in public storage.
class DatabaseBackupService {
  DatabaseBackupService({
    required AppDatabase appDatabase,
    required Directory backupDirectory,
  })  : _appDatabase = appDatabase,
        _backupDirectory = backupDirectory;

  final AppDatabase _appDatabase;
  final Directory _backupDirectory;

  Future<File> createBackup() async {
    await _backupDirectory.create(recursive: true);
    final db = await _appDatabase.database;
    final timestamp = DateTime.now().toUtc().toIso8601String()
        .replaceAll(':', '-');
    final destination = File(
      p.join(_backupDirectory.path, 'kushigrand-$timestamp.db'),
    );
    await db.execute('VACUUM INTO ?', [destination.path]);
    final validation = await validateBackup(destination);
    if (!validation.isValid) {
      if (await destination.exists()) await destination.delete();
      throw StateError(validation.error ?? 'Backup validation failed.');
    }
    return destination;
  }

  /// Deletes only a backup file owned by this service's backup directory.
  ///
  /// Resolving symbolic links before checking the parent prevents a crafted
  /// path or symlink from being used to delete files outside the backup area.
  Future<void> deleteBackup(File backup) async {
    final backupDirectoryPath = await _backupDirectory.resolveSymbolicLinks();
    final backupPath = await backup.resolveSymbolicLinks();
    final basename = p.basename(backupPath);
    if (p.dirname(backupPath) != backupDirectoryPath ||
        !basename.startsWith('kushigrand-') ||
        p.extension(basename) != '.db') {
      throw ArgumentError.value(
        backup.path,
        'backup',
        'Only Kushi Grand backup files inside the backup directory can be deleted.',
      );
    }
    await File(backupPath).delete();
  }

  Future<DatabaseBackupValidation> validateBackup(File backup) async {
    if (!await backup.exists() || await backup.length() == 0) {
      return const DatabaseBackupValidation(
        isValid: false,
        schemaVersion: null,
        error: 'Backup file is missing or empty.',
      );
    }
    Database? candidate;
    try {
      candidate = await openDatabase(
        backup.path,
        readOnly: true,
        singleInstance: false,
      );
      final integrity = await candidate.rawQuery('PRAGMA integrity_check');
      final result = integrity.isEmpty ? null : integrity.first.values.first;
      final version = await candidate.getVersion();
      if (result != 'ok') {
        return DatabaseBackupValidation(
          isValid: false,
          schemaVersion: version,
          error: 'SQLite integrity check failed.',
        );
      }
      if (version != AppDatabase.schemaVersion) {
        return DatabaseBackupValidation(
          isValid: false,
          schemaVersion: version,
          error: 'Unsupported database schema version: $version.',
        );
      }
      return DatabaseBackupValidation(isValid: true, schemaVersion: version);
    } catch (error) {
      return DatabaseBackupValidation(
        isValid: false,
        schemaVersion: null,
        error: 'Could not open backup: $error',
      );
    } finally {
      if (candidate != null && candidate.isOpen) await candidate.close();
    }
  }

  Future<void> restoreBackup(File backup) async {
    final validation = await validateBackup(backup);
    if (!validation.isValid) {
      throw FormatException(validation.error ?? 'The selected backup is invalid.');
    }
    final currentDb = await _appDatabase.database;
    final databasePath = currentDb.path;
    if (databasePath == inMemoryDatabasePath) {
      throw StateError('Restore requires a file-backed database.');
    }
    final stamp = DateTime.now().microsecondsSinceEpoch;
    final rollback = File('$databasePath.restore-$stamp');
    final staged = File('$databasePath.staged-$stamp');

    // Preserve a consistent rollback snapshot before closing the live DB.
    await currentDb.execute('VACUUM INTO ?', [rollback.path]);
    await _appDatabase.close();
    try {
      await backup.copy(staged.path);
      await _removeSidecars(databasePath);
      final live = File(databasePath);
      if (await live.exists()) await live.delete();
      await staged.rename(databasePath);

      final restoredDb = await _appDatabase.database;
      final integrity = await restoredDb.rawQuery('PRAGMA integrity_check');
      if (integrity.isEmpty ||
          integrity.first.values.first != 'ok' ||
          await restoredDb.getVersion() != AppDatabase.schemaVersion) {
        throw StateError('Restored database failed post-restore validation.');
      }
      await rollback.delete();
    } catch (_) {
      await _appDatabase.close();
      final live = File(databasePath);
      if (await live.exists()) await live.delete();
      if (await rollback.exists()) await rollback.rename(databasePath);
      if (await staged.exists()) await staged.delete();
      await _removeSidecars(databasePath);
      await _appDatabase.database;
      rethrow;
    }
  }

  Future<void> _removeSidecars(String databasePath) async {
    for (final suffix in ['-wal', '-shm']) {
      final sidecar = File('$databasePath$suffix');
      if (await sidecar.exists()) await sidecar.delete();
    }
  }
}
