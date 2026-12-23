import 'package:sqflite/sqflite.dart';

import '../data/app_database.dart';
import '../data/sync_inbox_processor.dart';
import '../data/sync_inbox_repository.dart';
import 'cloud_pos_api_client.dart';

/// Pulls cloud changes into the durable inbox before advancing the local cursor.
///
/// The cursor advances only after every event in a page has been durably
/// recorded (or identified as this terminal's own event). Domain application
/// is delegated to the existing transactional inbox processor. Deferred
/// dependencies remain in the inbox and are retried on subsequent sync runs.
class CloudSyncReconciler {
  CloudSyncReconciler(this._database);

  final AppDatabase _database;

  Future<CloudReconcileResult> pullAndApply({
    required CloudChangesClient client,
    required String restaurantId,
    required String deviceId,
    int pageSize = 100,
    int maxPages = 5,
  }) async {
    if (restaurantId.trim().isEmpty || deviceId.trim().isEmpty ||
        pageSize < 1 || pageSize > 200 || maxPages < 1 || maxPages > 20) {
      throw ArgumentError('Invalid cloud reconciliation configuration.');
    }

    final db = await _database.database;
    final inbox = SyncInboxRepository(_database);
    final processor = SyncInboxProcessor(_database);
    var cursor = await _readCursor(db, restaurantId, deviceId);
    var received = 0;
    var skippedOwn = 0;
    var processed = 0;
    var rejected = 0;
    var pages = 0;
    var hasMore = true;

    while (hasMore && pages < maxPages) {
      final response = await client.pullChanges(
        afterSequenceId: cursor,
        limit: pageSize,
      );
      final changes = response['changes'];
      final nextCursor = response['next_cursor'];
      final responseHasMore = response['has_more'];
      if (changes is! List || nextCursor is! int ||
          nextCursor < cursor || responseHasMore is! bool) {
        throw const FormatException('Cloud change feed returned an invalid page envelope.');
      }

      var highestSequence = cursor;
      for (final raw in changes) {
        if (raw is! Map) {
          throw const FormatException('Cloud change feed contains an invalid event.');
        }
        final change = Map<String, dynamic>.from(raw);
        final sequence = change['sequence_id'];
        final sourceDeviceId = change['source_device_id'];
        final entityType = change['entity_type'];
        final entityId = change['entity_id'];
        final operation = change['operation'];
        final payload = change['payload'];
        if (sequence is! int || sequence <= cursor || sequence > nextCursor ||
            sourceDeviceId is! String || sourceDeviceId.isEmpty ||
            entityType is! String || entityType.isEmpty ||
            entityId is! String || entityId.isEmpty ||
            operation is! String || (operation != 'upsert' && operation != 'delete' && operation != 'command') ||
            payload is! Map) {
          throw const FormatException('Cloud change feed contains an invalid event envelope.');
        }
        if (sequence <= highestSequence) {
          throw const FormatException('Cloud change feed sequence is not strictly increasing.');
        }
        highestSequence = sequence;

        // The terminal already applied its own local outbox event. Skipping
        // its echo prevents duplicate local inserts and state transitions.
        if (sourceDeviceId == deviceId) {
          skippedOwn++;
          continue;
        }

        final createdAt = change['created_at'];
        final receivedAt = createdAt is String
            ? DateTime.tryParse(createdAt)?.toUtc().millisecondsSinceEpoch
            : null;
        final receipt = await inbox.receiveCloud(
          sourceDeviceId: sourceDeviceId,
          sequenceId: sequence,
          entityType: entityType,
          entityId: entityId,
          operation: operation,
          payload: Map<String, Object?>.from(payload),
          idempotencyKey: change['idempotency_key'] is String
              ? change['idempotency_key'] as String : null,
          receivedAtUtcMs: receivedAt,
        );
        if (!receipt.duplicate) received++;
      }

      if (changes.isNotEmpty && highestSequence != nextCursor) {
        throw const FormatException('Cloud change feed cursor does not match the last event.');
      }
      if (changes.isEmpty && nextCursor != cursor) {
        throw const FormatException('Cloud change feed advanced without returning events.');
      }

      // The inbox writes above are independently committed and idempotent.
      // A crash before this cursor update safely replays the same page.
      if (nextCursor > cursor) {
        // Multiple foreground/background sync triggers can overlap. Never let
        // a slower response overwrite a cursor committed by a newer page.
        cursor = await db.transaction((txn) =>
          advanceCursor(txn, restaurantId, deviceId, nextCursor));
      }

      final result = await processor.processReceived();
      processed += result.processed;
      rejected += result.rejected;
      pages++;
      hasMore = responseHasMore;
      if (changes.isEmpty) hasMore = false;
    }

    return CloudReconcileResult(
      cursor: cursor,
      pages: pages,
      received: received,
      skippedOwn: skippedOwn,
      processed: processed,
      rejected: rejected,
      morePending: hasMore,
    );
  }

  /// Advances a cursor monotonically, including when reconciliation calls
  /// overlap and complete out of order. Returns the durable cursor value.
  static Future<int> advanceCursor(
    Transaction txn,
    String restaurantId,
    String deviceId,
    int candidate,
  ) async {
    if (candidate < 0) throw ArgumentError.value(candidate, 'candidate');
    final now = DateTime.now().toUtc().millisecondsSinceEpoch;
    await txn.rawInsert('''
      INSERT INTO cloud_sync_cursors
        (restaurant_id, device_id, sequence_id, updated_at_utc_ms)
      VALUES (?, ?, ?, ?)
      ON CONFLICT(restaurant_id, device_id) DO UPDATE SET
        sequence_id = MAX(cloud_sync_cursors.sequence_id, excluded.sequence_id),
        updated_at_utc_ms = CASE
          WHEN excluded.sequence_id > cloud_sync_cursors.sequence_id
          THEN excluded.updated_at_utc_ms
          ELSE cloud_sync_cursors.updated_at_utc_ms
        END
    ''', [restaurantId, deviceId, candidate, now]);
    final rows = await txn.query('cloud_sync_cursors',
      columns: ['sequence_id'],
      where: 'restaurant_id = ? AND device_id = ?',
      whereArgs: [restaurantId, deviceId], limit: 1);
    if (rows.isEmpty) throw StateError('Cloud sync cursor was not persisted.');
    return rows.single['sequence_id'] as int;
  }

  Future<int> _readCursor(Database db, String restaurantId, String deviceId) async {
    final rows = await db.query(
      'cloud_sync_cursors',
      columns: ['sequence_id'],
      where: 'restaurant_id = ? AND device_id = ?',
      whereArgs: [restaurantId, deviceId],
      limit: 1,
    );
    return rows.isEmpty ? 0 : rows.single['sequence_id'] as int;
  }
}

class CloudReconcileResult {
  const CloudReconcileResult({
    required this.cursor,
    required this.pages,
    required this.received,
    required this.skippedOwn,
    required this.processed,
    required this.rejected,
    required this.morePending,
  });

  final int cursor;
  final int pages;
  final int received;
  final int skippedOwn;
  final int processed;
  final int rejected;
  final bool morePending;
}
