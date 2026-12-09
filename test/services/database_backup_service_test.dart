import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:kushigrand_pos/data/app_database.dart';
import 'package:kushigrand_pos/services/database_backup_service.dart';

void main() {
  late Directory root;
  late AppDatabase appDatabase;
  late DatabaseBackupService backups;
  late Database db;

  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  setUp(() async {
    root = await Directory.systemTemp.createTemp('kushigrand-backup-test-');
    await Directory('${root.path}/backups').create();
    appDatabase = AppDatabase(databasePath: '${root.path}/live.db');
    db = await appDatabase.database;
    backups = DatabaseBackupService(
      appDatabase: appDatabase,
      backupDirectory: Directory('${root.path}/backups'),
    );
  });

  tearDown(() async {
    await appDatabase.close();
    if (await root.exists()) await root.delete(recursive: true);
  });

  test('creates a consistent, integrity-checked backup', () async {
    await db.insert('restaurants', {
      'id': 'restaurant-1',
      'name': 'Kushi Grand',
      'currency_code': 'INR',
      'created_at_utc_ms': 100,
      'updated_at_utc_ms': 100,
    });
    final backup = await backups.createBackup();
    final validation = await backups.validateBackup(backup);
    expect(await backup.exists(), isTrue);
    expect(validation.isValid, isTrue);
    expect(validation.schemaVersion, AppDatabase.schemaVersion);
  });

  test('automatically retains only the requested newest backups', () async {
    final first = await backups.createBackup(keepMostRecent: 3);
    final second = await backups.createBackup(keepMostRecent: 3);
    final third = await backups.createBackup(keepMostRecent: 2);

    final retained = await Directory('${root.path}/backups')
        .list()
        .where((entity) => entity is File)
        .cast<File>()
        .toList();

    expect(retained, hasLength(2));
    expect(await third.exists(), isTrue);
    expect(await first.exists(), isFalse);
    expect(await second.exists(), isTrue);
  });

  test('rejects unsafe backup retention limits', () async {
    await expectLater(
      backups.createBackup(keepMostRecent: 0),
      throwsArgumentError,
    );
    await expectLater(
      backups.createBackup(keepMostRecent: 101),
      throwsArgumentError,
    );
    expect(
      await Directory('${root.path}/backups').list().length,
      0,
    );
  });

  test('deletes a backup only from the configured backup directory', () async {
    final backup = await backups.createBackup();
    await backups.deleteBackup(backup);
    expect(await backup.exists(), isFalse);
  });

  test('refuses to delete a database outside the backup directory', () async {
    final outside = File('${root.path}/important.db');
    await outside.writeAsString('keep this file');
    await expectLater(
      backups.deleteBackup(outside),
      throwsArgumentError,
    );
    expect(await outside.readAsString(), 'keep this file');
  });

  test('restores a verified backup without losing its saved rows', () async {
    await db.insert('restaurants', {
      'id': 'restaurant-1',
      'name': 'Original Restaurant',
      'currency_code': 'INR',
      'created_at_utc_ms': 100,
      'updated_at_utc_ms': 100,
    });
    final backup = await backups.createBackup();
    await db.update(
      'restaurants',
      {'name': 'Changed After Backup'},
      where: 'id = ?',
      whereArgs: ['restaurant-1'],
    );
    await backups.restoreBackup(backup);
    db = await appDatabase.database;
    final rows = await db.query(
      'restaurants',
      where: 'id = ?',
      whereArgs: ['restaurant-1'],
    );
    expect(rows.single['name'], 'Original Restaurant');
    expect(await db.getVersion(), AppDatabase.schemaVersion);
  });

  test('rejects a corrupt backup before touching the live database', () async {
    await db.insert('restaurants', {
      'id': 'restaurant-1',
      'name': 'Keep Me',
      'currency_code': 'INR',
      'created_at_utc_ms': 100,
      'updated_at_utc_ms': 100,
    });
    final corrupt = File('${root.path}/corrupt.db');
    await corrupt.writeAsString('not a sqlite database');
    final validation = await backups.validateBackup(corrupt);
    expect(validation.isValid, isFalse);
    await expectLater(
      backups.restoreBackup(corrupt),
      throwsA(isA<FormatException>()),
    );
    final rows = await db.query('restaurants');
    expect(rows.single['name'], 'Keep Me');
  });
}
