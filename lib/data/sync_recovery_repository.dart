import 'app_database.dart';

/// Operator-facing recovery controls for durable sync records.
///
/// Retrying a dead-letter is explicit and preserves its original idempotency
/// key and payload. The receiver therefore remains protected against duplicate
/// writes if the original request reached the server before the connection
/// failed. This class never deletes or rewrites business data.
class SyncRecoveryRepository {
  SyncRecoveryRepository(this._database);

  final AppDatabase _database;

  /// Re-queues one reviewed dead-letter. Returns false when it is missing or
  /// is not currently failed. The original payload and key are never changed.
  Future<bool> retryDeadLetter(
    String idempotencyKey, {
    int? nowUtcMs,
  }) async {
    final key = idempotencyKey.trim();
    if (key.isEmpty) throw ArgumentError('An idempotency key is required.');
    final now = nowUtcMs ?? DateTime.now().toUtc().millisecondsSinceEpoch;
    final db = await _database.database;
    return db.transaction((txn) async {
      final rows = await txn.query(
        'sync_queue',
        columns: ['id'],
        where: "idempotency_key = ? AND status = 'failed'",
        whereArgs: [key],
        limit: 1,
      );
      if (rows.isEmpty) return false;
      await txn.update(
        'sync_queue',
        {
          'status': 'pending',
          'attempt_count': 0,
          'next_attempt_utc_ms': null,
          'last_error': null,
          'updated_at_utc_ms': now,
        },
        where: "id = ? AND status = 'failed'",
        whereArgs: [rows.single['id']],
      );
      return true;
    });
  }

  /// Re-queues one reviewed dead-letter by its opaque local row id.
  /// Payload and idempotency identity remain immutable.
  Future<bool> retryDeadLetterById(String queueId, {int? nowUtcMs}) async {
    final id = queueId.trim();
    if (id.isEmpty) throw ArgumentError('A queue record id is required.');
    final now = nowUtcMs ?? DateTime.now().toUtc().millisecondsSinceEpoch;
    final db = await _database.database;
    return db.transaction((txn) async {
      final changed = await txn.update(
        'sync_queue',
        {
          'status': 'pending',
          'attempt_count': 0,
          'next_attempt_utc_ms': null,
          'last_error': null,
          'updated_at_utc_ms': now,
        },
        where: "id = ? AND status = 'failed'",
        whereArgs: [id],
      );
      return changed == 1;
    });
  }

  /// Returns a compact operational snapshot without exposing payloads,
  /// credentials, or idempotency keys.
  Future<Map<String, Object?>> getDiagnostics({int recentFailureLimit = 20}) async {
    if (recentFailureLimit < 1 || recentFailureLimit > 100) {
      throw ArgumentError.value(
        recentFailureLimit,
        'recentFailureLimit',
        'Must be between 1 and 100.',
      );
    }
    final db = await _database.database;
    final queueRows = await db.rawQuery(
      'SELECT status, COUNT(*) AS count FROM sync_queue GROUP BY status',
    );
    final inboxRows = await db.rawQuery(
      'SELECT status, COUNT(*) AS count FROM sync_inbox GROUP BY status',
    );
    final queue = <String, int>{
      'pending': 0,
      'in_progress': 0,
      'synced': 0,
      'failed': 0,
    };
    final inbox = <String, int>{
      'received': 0,
      'processed': 0,
      'rejected': 0,
    };
    for (final row in queueRows) {
      queue[row['status'] as String] = row['count'] as int;
    }
    for (final row in inboxRows) {
      inbox[row['status'] as String] = row['count'] as int;
    }
    final syncStatusRows = await db.rawQuery(
      "SELECT MAX(CASE WHEN status='synced' THEN updated_at_utc_ms END) AS last_success_ms, "
      "SUM(CASE WHEN status='pending' AND (next_attempt_utc_ms IS NULL OR next_attempt_utc_ms<=?) THEN 1 ELSE 0 END) AS retry_due, "
      "SUM(CASE WHEN status='pending' AND next_attempt_utc_ms> ? THEN 1 ELSE 0 END) AS retry_scheduled "
      "FROM sync_queue",
      [DateTime.now().toUtc().millisecondsSinceEpoch,
       DateTime.now().toUtc().millisecondsSinceEpoch],
    );
    final failures = await db.query(
      'sync_queue',
      columns: [
        'id',
        'entity_type',
        'entity_id',
        'operation',
        'attempt_count',
        'last_error',
        'updated_at_utc_ms',
      ],
      where: "status = 'failed'",
      orderBy: 'updated_at_utc_ms DESC, id DESC',
      limit: recentFailureLimit,
    );
    final rejections = await db.query(
      'sync_inbox',
      columns: [
        'source_kind',
        'entity_type',
        'entity_id',
        'operation',
        'last_error',
        'received_at_utc_ms',
      ],
      where: "status = 'rejected'",
      orderBy: 'received_at_utc_ms DESC, id DESC',
      limit: recentFailureLimit,
    );
    return {
      'outbox': queue,
      'inbox': inbox,
      'dead_letters': failures,
      'rejected_inbox_events': rejections,
      'sync_status': {
        'last_successful_sync_utc_ms': syncStatusRows.single['last_success_ms'],
        'retry_due': (syncStatusRows.single['retry_due'] as num?)?.toInt() ?? 0,
        'retry_scheduled': (syncStatusRows.single['retry_scheduled'] as num?)?.toInt() ?? 0,
        'conflicts': inbox['rejected'] ?? 0,
      },
    };
  }
}
