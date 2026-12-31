import 'dart:convert';
import 'dart:math';

import 'package:sqflite/sqflite.dart';

import 'app_database.dart';

/// Persistent, restart-safe queue for room-service submissions.
class HotelRoomServiceOutbox {
  HotelRoomServiceOutbox(this._database);
  final AppDatabase _database;

  static const int maxAttempts = 8;
  static const int initialBackoffMs = 5000;
  static const int maxBackoffMs = 15 * 60 * 1000;

  static int retryDelayMs(int attempt) {
    final exponent = (attempt - 1).clamp(0, 20);
    final delay = initialBackoffMs * (1 << exponent);
    return delay > maxBackoffMs ? maxBackoffMs : delay;
  }

  static String createKey() {
    final random = Random.secure();
    final bytes = List<int>.generate(16, (_) => random.nextInt(256));
    bytes[6] = (bytes[6] & 15) | 64;
    bytes[8] = (bytes[8] & 63) | 128;
    final value = bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
    return '${value.substring(0, 8)}-${value.substring(8, 12)}-${value.substring(12, 16)}-${value.substring(16, 20)}-${value.substring(20)}';
  }

  Future<void> enqueue({required String key, required String hotelId,
    required String restaurantId, required String reservationId,
    required List<Map<String, Object?>> items, required String? notes}) async {
    final now = DateTime.now().toUtc().millisecondsSinceEpoch;
    final db = await _database.database;
    await db.insert('hotel_room_service_outbox', {
      'idempotency_key': key, 'hotel_id': hotelId, 'restaurant_id': restaurantId,
      'reservation_id': reservationId,
      'request_json': jsonEncode({'items': items, 'notes': notes}),
      'status': 'pending', 'attempt_count': 0, 'next_retry_at_utc_ms': now,
      'is_permanent_failure': 0,
      'created_at_utc_ms': now, 'updated_at_utc_ms': now,
    }, conflictAlgorithm: ConflictAlgorithm.abort);
  }

  Future<List<Map<String, Object?>>> pending({int limit = 50}) async {
    final db = await _database.database;
    final now = DateTime.now().toUtc().millisecondsSinceEpoch;
    return db.query('hotel_room_service_outbox',
      where: "status IN ('pending','failed') AND is_permanent_failure = 0 AND (next_retry_at_utc_ms IS NULL OR next_retry_at_utc_ms <= ?)",
      whereArgs: [now], orderBy: 'created_at_utc_ms', limit: limit);
  }

  Future<void> markAttemptStarted(String key) async {
    final db = await _database.database;
    await db.rawUpdate('''UPDATE hotel_room_service_outbox
      SET attempt_count = attempt_count + 1, updated_at_utc_ms = ?
      WHERE idempotency_key = ? AND is_permanent_failure = 0
        AND status IN ('pending','failed')''',
      [DateTime.now().toUtc().millisecondsSinceEpoch, key]);
  }

  Future<void> markSubmitted(String key, String orderId) async {
    final db = await _database.database;
    await db.update('hotel_room_service_outbox', {
      'status': 'submitted', 'server_order_id': orderId, 'last_error': null,
      'next_retry_at_utc_ms': null, 'is_permanent_failure': 0,
      'updated_at_utc_ms': DateTime.now().toUtc().millisecondsSinceEpoch,
    }, where: 'idempotency_key = ?', whereArgs: [key]);
  }

  Future<void> markFailed(String key, Object error, {bool permanent = false}) async {
    final db = await _database.database;
    final rows = await db.query('hotel_room_service_outbox', columns: ['attempt_count'],
      where: 'idempotency_key = ?', whereArgs: [key], limit: 1);
    if (rows.isEmpty) return;
    final attempts = rows.first['attempt_count'] as int;
    final terminal = permanent || attempts >= maxAttempts;
    final now = DateTime.now().toUtc().millisecondsSinceEpoch;
    final message = error.toString();
    await db.update('hotel_room_service_outbox', {
      'status': 'failed', 'is_permanent_failure': terminal ? 1 : 0,
      'next_retry_at_utc_ms': terminal ? null : now + retryDelayMs(attempts),
      'last_error': message.substring(0, message.length > 1000 ? 1000 : message.length),
      'updated_at_utc_ms': now,
    }, where: 'idempotency_key = ?', whereArgs: [key]);
  }

  Future<void> retryNow(String key) async {
    final db = await _database.database;
    final now = DateTime.now().toUtc().millisecondsSinceEpoch;
    await db.update('hotel_room_service_outbox', {
      'status': 'pending', 'is_permanent_failure': 0,
      'next_retry_at_utc_ms': now, 'last_error': null, 'updated_at_utc_ms': now,
    }, where: "idempotency_key = ? AND status = 'failed'", whereArgs: [key]);
  }

  Future<List<Map<String, Object?>>> recentForReservation(String reservationId) async {
    final db = await _database.database;
    return db.query('hotel_room_service_outbox', where: 'reservation_id = ?',
      whereArgs: [reservationId], orderBy: 'created_at_utc_ms DESC', limit: 30);
  }
}
