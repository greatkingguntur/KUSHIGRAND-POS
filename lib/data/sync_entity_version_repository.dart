import 'dart:convert';

import 'package:sqflite/sqflite.dart';

import 'app_database.dart';

/// Transactional access to the local sync version and conflict ledgers.
class SyncEntityVersionRepository {
  SyncEntityVersionRepository(this._database);

  final AppDatabase _database;

  Future<int> recordLocalChange({
    required String entityType,
    required String entityId,
    required String eventId,
    int? nowUtcMs,
  }) async {
    _validateIdentity(entityType, entityId);
    if (eventId.trim().isEmpty) throw ArgumentError('eventId is required.');
    final now = nowUtcMs ?? DateTime.now().toUtc().millisecondsSinceEpoch;
    final db = await _database.database;
    return db.transaction((txn) async {
      final rows = await txn.query('sync_entity_versions',
        columns: ['local_version', 'remote_version'],
        where: 'entity_type = ? AND entity_id = ?',
        whereArgs: [entityType, entityId], limit: 1);
      final local = rows.isEmpty ? 0 : rows.single['local_version'] as int;
      final remote = rows.isEmpty ? 0 : rows.single['remote_version'] as int;
      final next = local + 1;
      await txn.insert('sync_entity_versions', {
        'entity_type': entityType, 'entity_id': entityId,
        'local_version': next, 'remote_version': remote,
        'last_event_id': eventId, 'updated_at_utc_ms': now,
      }, conflictAlgorithm: ConflictAlgorithm.replace);
      return next;
    });
  }

  Future<void> recordRemoteVersion({
    required String entityType,
    required String entityId,
    required int remoteVersion,
    required String eventId,
    int? nowUtcMs,
  }) async {
    _validateIdentity(entityType, entityId);
    if (remoteVersion < 0) throw ArgumentError.value(remoteVersion, 'remoteVersion');
    if (eventId.trim().isEmpty) throw ArgumentError('eventId is required.');
    final now = nowUtcMs ?? DateTime.now().toUtc().millisecondsSinceEpoch;
    final db = await _database.database;
    await db.transaction((txn) async {
      final rows = await txn.query('sync_entity_versions',
        where: 'entity_type = ? AND entity_id = ?',
        whereArgs: [entityType, entityId], limit: 1);
      final local = rows.isEmpty ? 0 : rows.single['local_version'] as int;
      final priorRemote = rows.isEmpty ? 0 : rows.single['remote_version'] as int;
      if (remoteVersion < priorRemote) return;
      await txn.insert('sync_entity_versions', {
        'entity_type': entityType, 'entity_id': entityId,
        'local_version': local, 'remote_version': remoteVersion,
        'last_event_id': eventId, 'updated_at_utc_ms': now,
      }, conflictAlgorithm: ConflictAlgorithm.replace);
    });
  }

  Future<String> recordConflict({
    required String conflictId,
    required String entityType,
    required String entityId,
    required int localVersion,
    required int remoteVersion,
    required Map<String, Object?> localPayload,
    required Map<String, Object?> remotePayload,
    int? nowUtcMs,
  }) async {
    _validateIdentity(entityType, entityId);
    if (conflictId.trim().isEmpty || localVersion < 0 || remoteVersion < 0) {
      throw ArgumentError('Conflict identity and non-negative versions are required.');
    }
    final now = nowUtcMs ?? DateTime.now().toUtc().millisecondsSinceEpoch;
    final db = await _database.database;
    await db.insert('sync_entity_conflicts', {
      'id': conflictId, 'entity_type': entityType, 'entity_id': entityId,
      'local_version': localVersion, 'remote_version': remoteVersion,
      'local_payload_json': jsonEncode(localPayload),
      'remote_payload_json': jsonEncode(remotePayload),
      'status': 'pending', 'created_at_utc_ms': now,
    }, conflictAlgorithm: ConflictAlgorithm.ignore);
    return conflictId;
  }

  Future<bool> resolveConflict({
    required String conflictId,
    required String resolution,
    required String note,
    int? nowUtcMs,
  }) async {
    const allowed = {'resolved_local', 'resolved_remote', 'rejected'};
    if (!allowed.contains(resolution)) throw ArgumentError.value(resolution, 'resolution');
    if (note.trim().isEmpty) throw ArgumentError('A resolution note is required.');
    final now = nowUtcMs ?? DateTime.now().toUtc().millisecondsSinceEpoch;
    final db = await _database.database;
    final changed = await db.update('sync_entity_conflicts', {
      'status': resolution,
      'resolution_note': note.trim().substring(0, note.trim().length > 1000 ? 1000 : note.trim().length),
      'resolved_at_utc_ms': now,
    }, where: "id = ? AND status = 'pending'", whereArgs: [conflictId]);
    return changed == 1;
  }

  Future<Map<String, Object?>?> getVersion(String entityType, String entityId) async {
    _validateIdentity(entityType, entityId);
    final db = await _database.database;
    final rows = await db.query('sync_entity_versions',
      where: 'entity_type = ? AND entity_id = ?',
      whereArgs: [entityType, entityId], limit: 1);
    return rows.isEmpty ? null : rows.single;
  }

  void _validateIdentity(String entityType, String entityId) {
    if (entityType.trim().isEmpty || entityId.trim().isEmpty) {
      throw ArgumentError('Entity type and ID are required.');
    }
  }
}
