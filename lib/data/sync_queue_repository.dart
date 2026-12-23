import 'dart:convert';

import 'package:sqflite/sqflite.dart';

import 'app_database.dart';

/// Local outbox lifecycle for device-to-master synchronization.
///
/// This class deliberately does not perform network I/O. A transport must send
/// each claimed event and acknowledge it only after the master confirms durable
/// acceptance. Expired leases make interrupted sends safe to retry.
class SyncQueueRepository {
  SyncQueueRepository(this._database);

  final AppDatabase _database;

  static const int defaultMaxAttempts = 8;
  static const int _maxBackoffMs = 15 * 60 * 1000;

  Future<List<Map<String, Object?>>> claimBatch({
    int limit = 50,
    int leaseDurationMs = 30000,
    int maxAttempts = defaultMaxAttempts,
    int? nowUtcMs,
    List<String> excludeEntityTypes = const [],
  }) async {
    if (limit < 1 || limit > 500) {
      throw ArgumentError.value(limit, 'limit', 'Must be between 1 and 500.');
    }
    if (leaseDurationMs < 1000) {
      throw ArgumentError.value(leaseDurationMs, 'leaseDurationMs', 'Must be at least 1000 ms.');
    }
    if (maxAttempts < 1) {
      throw ArgumentError.value(maxAttempts, 'maxAttempts', 'Must be positive.');
    }

    final now = nowUtcMs ?? DateTime.now().toUtc().millisecondsSinceEpoch;
    final leaseUntil = now + leaseDurationMs;
    final db = await _database.database;
    return db.transaction((txn) async {
      // Do not leave poison events cycling forever.
      await txn.update(
        'sync_queue',
        {'status': 'failed', 'last_error': 'Maximum delivery attempts exceeded.',
          'next_attempt_utc_ms': null, 'updated_at_utc_ms': now},
        where: "status IN ('pending', 'in_progress') AND attempt_count >= ?",
        whereArgs: [maxAttempts],
      );

      final exclusion = excludeEntityTypes.isEmpty
          ? ''
          : ' AND entity_type NOT IN (${List.filled(excludeEntityTypes.length, '?').join(', ')})';
      final rows = await txn.query(
        'sync_queue',
        where: "((status = 'pending' AND (next_attempt_utc_ms IS NULL OR next_attempt_utc_ms <= ?)) "
            "OR (status = 'in_progress' AND next_attempt_utc_ms <= ?))$exclusion",
        whereArgs: [now, now, ...excludeEntityTypes],
        orderBy: '''
          created_at_utc_ms ASC,
          CASE
            -- Hotel hierarchy parents must reach the Master before their
            -- dependent snapshots. UUID event IDs are random, so relying on
            -- the final id sort can send a floor or room before its parents.
            WHEN entity_type = 'hotel_property' THEN 0
            WHEN entity_type = 'hotel_building' THEN 1
            WHEN entity_type = 'hotel_room_type' THEN 2
            WHEN entity_type = 'hotel_floor' THEN 3
            WHEN entity_type = 'hotel_amenity' THEN 4
            WHEN entity_type = 'hotel_tariff' THEN 5
            WHEN entity_type = 'hotel_room' THEN 6
            WHEN entity_type LIKE 'hotel_%' THEN 7
            WHEN entity_type = 'menu_item' THEN 8
            WHEN entity_type = 'menu_customization' AND payload_json LIKE '%"kind":"group"%' THEN 9
            WHEN entity_type = 'menu_customization' AND payload_json LIKE '%"kind":"option"%' THEN 10
            WHEN entity_type = 'menu_customization' AND payload_json LIKE '%"kind":"assignment"%' THEN 11
            ELSE 12
          END,
          id ASC
        ''',
        limit: limit,
      );
      final claimed = <Map<String, Object?>>[];
      for (final row in rows) {
        final attempts = (row['attempt_count'] as int) + 1;
        await txn.update(
          'sync_queue',
          {'status': 'in_progress', 'attempt_count': attempts,
            'next_attempt_utc_ms': leaseUntil, 'updated_at_utc_ms': now},
          where: 'id = ? AND status = ?',
          whereArgs: [row['id'], row['status']],
        );
        final decoded = jsonDecode(row['payload_json'] as String);
        if (decoded is! Map<String, dynamic>) {
          await txn.update('sync_queue', {
            'status': 'failed', 'last_error': 'Sync payload must be a JSON object.',
            'next_attempt_utc_ms': null, 'updated_at_utc_ms': now,
          }, where: 'id = ?', whereArgs: [row['id']]);
          continue;
        }
        final entityType = row['entity_type'] as String;
        final entityId = row['entity_id'] as String;
        final idempotencyKey = row['idempotency_key'] as String;
        final recordedEvent = await txn.query('sync_local_version_events',
          columns: ['event_id'], where: 'event_id = ?',
          whereArgs: [idempotencyKey], limit: 1);
        if (recordedEvent.isEmpty) {
          final versionRows = await txn.query('sync_entity_versions',
            columns: ['local_version', 'remote_version'],
            where: 'entity_type = ? AND entity_id = ?',
            whereArgs: [entityType, entityId], limit: 1);
          final prior = versionRows.isEmpty ? null : versionRows.single;
          final nextLocal = (prior == null ? 0 : prior['local_version'] as int) + 1;
          final priorRemote = prior == null ? 0 : prior['remote_version'] as int;
          await txn.insert('sync_entity_versions', {
            'entity_type': entityType, 'entity_id': entityId,
            'local_version': nextLocal, 'remote_version': priorRemote,
            'last_event_id': idempotencyKey, 'updated_at_utc_ms': now,
          }, conflictAlgorithm: ConflictAlgorithm.replace);
          await txn.insert('sync_local_version_events', {
            'event_id': idempotencyKey, 'entity_type': entityType,
            'entity_id': entityId, 'local_version': nextLocal,
            'created_at_utc_ms': now,
          });
        }
        claimed.add({
          'id': row['id'],
          'entity_type': row['entity_type'],
          'entity_id': row['entity_id'],
          'operation': row['operation'],
          'payload': Map<String, Object?>.from(decoded),
          'idempotency_key': row['idempotency_key'],
          'attempt_count': attempts,
          'created_at_utc_ms': row['created_at_utc_ms'],
        });
      }
      return claimed;
    });
  }

  /// Marks a delivery complete only when its idempotency key is known.
  /// Repeated acknowledgements are harmless.
  Future<bool> acknowledge(String idempotencyKey, {int? nowUtcMs}) async {
    final now = nowUtcMs ?? DateTime.now().toUtc().millisecondsSinceEpoch;
    final db = await _database.database;
    return db.transaction((txn) async {
      final rows = await txn.query('sync_queue',
        columns: ['status'], where: 'idempotency_key = ?',
        whereArgs: [idempotencyKey], limit: 1);
      if (rows.isEmpty) return false;
      if (rows.single['status'] == 'synced') return true;
      if (rows.single['status'] != 'in_progress') return false;
      await txn.update('sync_queue', {
        'status': 'synced', 'next_attempt_utc_ms': null,
        'last_error': null, 'updated_at_utc_ms': now,
      }, where: 'idempotency_key = ?', whereArgs: [idempotencyKey]);
      return true;
    });
  }

  /// Releases a failed delivery with capped exponential backoff.
  Future<bool> recordFailure(
    String idempotencyKey, {
    required String error,
    int? nowUtcMs,
    int maxAttempts = defaultMaxAttempts,
  }) async {
    final now = nowUtcMs ?? DateTime.now().toUtc().millisecondsSinceEpoch;
    final cleanError = error.trim();
    if (cleanError.isEmpty) throw ArgumentError('A failure reason is required.');
    final db = await _database.database;
    return db.transaction((txn) async {
      final rows = await txn.query('sync_queue',
        columns: ['status', 'attempt_count'], where: 'idempotency_key = ?',
        whereArgs: [idempotencyKey], limit: 1);
      if (rows.isEmpty || rows.single['status'] != 'in_progress') return false;
      final attempts = rows.single['attempt_count'] as int;
      final exhausted = attempts >= maxAttempts;
      final exponent = (attempts - 1).clamp(0, 20).toInt();
      final delay = (1000 * (1 << exponent)).clamp(1000, _maxBackoffMs).toInt();
      await txn.update('sync_queue', {
        'status': exhausted ? 'failed' : 'pending',
        'next_attempt_utc_ms': exhausted ? null : now + delay,
        'last_error': cleanError.length > 1000 ? cleanError.substring(0, 1000) : cleanError,
        'updated_at_utc_ms': now,
      }, where: 'idempotency_key = ?', whereArgs: [idempotencyKey]);
      return true;
    });
  }

  /// Permanently rejects an event that the master explicitly cannot apply.
  /// Unlike recordFailure, this does not schedule another network attempt.
  Future<bool> reject(String idempotencyKey, {
    required String reason,
    int? nowUtcMs,
  }) async {
    final cleanReason = reason.trim();
    if (cleanReason.isEmpty) throw ArgumentError('A rejection reason is required.');
    final now = nowUtcMs ?? DateTime.now().toUtc().millisecondsSinceEpoch;
    final db = await _database.database;
    return db.transaction((txn) async {
      final rows = await txn.query('sync_queue',
        columns: ['status'],
        where: 'idempotency_key = ?',
        whereArgs: [idempotencyKey],
        limit: 1);
      if (rows.isEmpty || rows.single['status'] != 'in_progress') return false;
      await txn.update('sync_queue', {
        'status': 'failed',
        'next_attempt_utc_ms': null,
        'last_error': cleanReason.length > 1000
            ? cleanReason.substring(0, 1000) : cleanReason,
        'updated_at_utc_ms': now,
      }, where: 'idempotency_key = ?', whereArgs: [idempotencyKey]);
      return true;
    });
  }

  /// Returns permanent/exhausted failures for operator diagnosis. Payloads and
  /// idempotency keys are deliberately excluded from the UI-facing result.
  Future<List<Map<String, Object?>>> getFailedEvents({int limit = 100}) async {
    if (limit < 1 || limit > 500) {
      throw ArgumentError.value(limit, 'limit', 'Must be between 1 and 500.');
    }
    final db = await _database.database;
    return db.query(
      'sync_queue',
      columns: ['entity_type', 'entity_id', 'operation', 'attempt_count',
        'last_error', 'created_at_utc_ms'],
      where: "status = 'failed'",
      orderBy: 'updated_at_utc_ms DESC, id DESC',
      limit: limit,
    );
  }

  /// Requeues failed deliveries for an operator-requested recovery attempt.
  /// Keeps the original event ID and idempotency key so a retry cannot create
  /// a second business operation on the server.
  Future<int> retryFailedEvents({int limit = 100, int? nowUtcMs}) async {
    if (limit < 1 || limit > 500) {
      throw ArgumentError.value(limit, 'limit', 'Must be between 1 and 500.');
    }
    final now = nowUtcMs ?? DateTime.now().toUtc().millisecondsSinceEpoch;
    final db = await _database.database;
    return db.transaction((txn) async {
      final rows = await txn.query(
        'sync_queue',
        columns: ['id'],
        where: "status = 'failed'",
        orderBy: 'updated_at_utc_ms ASC, id ASC',
        limit: limit,
      );
      for (final row in rows) {
        await txn.update('sync_queue', {
          'status': 'pending',
          'attempt_count': 0,
          'next_attempt_utc_ms': null,
          'last_error': null,
          'updated_at_utc_ms': now,
        }, where: "id = ? AND status = 'failed'", whereArgs: [row['id']]);
      }
      return rows.length;
    });
  }

  /// Health snapshot exposes queue counts and the oldest outstanding age,
  /// without exposing payloads, event IDs, or idempotency keys.
  Future<Map<String, int?>> getHealthSnapshot({int? nowUtcMs}) async {
    final now = nowUtcMs ?? DateTime.now().toUtc().millisecondsSinceEpoch;
    final db = await _database.database;
    final counts = await getStats();
    final oldest = await db.rawQuery(
      "SELECT MIN(created_at_utc_ms) AS oldest FROM sync_queue WHERE status IN ('pending', 'in_progress', 'failed')");
    final last = await db.rawQuery(
      "SELECT MAX(updated_at_utc_ms) AS latest FROM sync_queue");
    final oldestValue = oldest.single['oldest'] as int?;
    return {
      'pending': counts['pending'],
      'in_progress': counts['in_progress'],
      'synced': counts['synced'],
      'failed': counts['failed'],
      'oldest_outstanding_age_ms': oldestValue == null ? 0 : (now - oldestValue).clamp(0, now),
      'last_activity_utc_ms': last.single['latest'] as int?,
    };
  }

  Future<Map<String, int>> getStats() async {
    final db = await _database.database;
    final rows = await db.rawQuery(
      "SELECT status, COUNT(*) AS count FROM sync_queue GROUP BY status");
    final result = <String, int>{
      'pending': 0, 'in_progress': 0, 'synced': 0, 'failed': 0,
    };
    for (final row in rows) {
      result[row['status'] as String] = row['count'] as int;
    }
    return result;
  }
}
