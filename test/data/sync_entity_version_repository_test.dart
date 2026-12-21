import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:kushigrand_pos/data/app_database.dart';
import 'package:kushigrand_pos/data/sync_entity_version_repository.dart';

void main() {
  late AppDatabase database;
  late SyncEntityVersionRepository versions;

  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  setUp(() async {
    database = AppDatabase(databasePath: inMemoryDatabasePath);
    await database.database;
    versions = SyncEntityVersionRepository(database);
  });

  tearDown(() async => database.close());

  test('increments local version while preserving remote version', () async {
    await versions.recordRemoteVersion(
      entityType: 'menu_item', entityId: 'item-1',
      remoteVersion: 4, eventId: 'remote-event-4', nowUtcMs: 100,
    );
    expect(await versions.recordLocalChange(
      entityType: 'menu_item', entityId: 'item-1',
      eventId: 'local-event-1', nowUtcMs: 200,
    ), 1);
    final row = await versions.getVersion('menu_item', 'item-1');
    expect(row?['local_version'], 1);
    expect(row?['remote_version'], 4);
    expect(row?['last_event_id'], 'local-event-1');
  });

  test('does not move remote version backwards', () async {
    await versions.recordRemoteVersion(
      entityType: 'menu_item', entityId: 'item-1',
      remoteVersion: 8, eventId: 'remote-event-8', nowUtcMs: 100,
    );
    await versions.recordRemoteVersion(
      entityType: 'menu_item', entityId: 'item-1',
      remoteVersion: 3, eventId: 'stale-event-3', nowUtcMs: 200,
    );
    final row = await versions.getVersion('menu_item', 'item-1');
    expect(row?['remote_version'], 8);
    expect(row?['last_event_id'], 'remote-event-8');
  });

  test('records conflicts once and resolves only pending conflicts', () async {
    await versions.recordConflict(
      conflictId: 'conflict-1', entityType: 'payment',
      entityId: 'payment-1', localVersion: 2, remoteVersion: 3,
      localPayload: {'amount_paise': 500},
      remotePayload: {'amount_paise': 700}, nowUtcMs: 100,
    );
    await versions.recordConflict(
      conflictId: 'conflict-1', entityType: 'payment',
      entityId: 'payment-1', localVersion: 9, remoteVersion: 9,
      localPayload: {'amount_paise': 900},
      remotePayload: {'amount_paise': 900}, nowUtcMs: 200,
    );
    expect(await versions.resolveConflict(
      conflictId: 'conflict-1', resolution: 'rejected',
      note: 'Financial event requires operator review.', nowUtcMs: 300,
    ), isTrue);
    expect(await versions.resolveConflict(
      conflictId: 'conflict-1', resolution: 'resolved_remote',
      note: 'Second resolution must not overwrite the first.', nowUtcMs: 400,
    ), isFalse);
    final db = await database.database;
    final rows = await db.query('sync_entity_conflicts',
      where: 'id = ?', whereArgs: ['conflict-1']);
    expect(rows.single['status'], 'rejected');
    expect(rows.single['local_version'], 2);
    expect(rows.single['remote_version'], 3);
  });

  test('rejects invalid identities and resolution values', () async {
    await expectLater(
      versions.recordLocalChange(
        entityType: '', entityId: 'item-1', eventId: 'event-1',
      ),
      throwsArgumentError,
    );
    await expectLater(
      versions.resolveConflict(
        conflictId: 'missing', resolution: 'overwrite',
        note: 'Invalid resolution',
      ),
      throwsArgumentError,
    );
  });
}
