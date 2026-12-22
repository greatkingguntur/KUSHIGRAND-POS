import 'dart:convert';
import 'dart:math';

import 'package:sqflite/sqflite.dart';

import 'app_database.dart';

typedef HotelWorkspaceWrite = ({String entityType, String entityId, String hotelId, Map<String, Object?> payload});

/// Durable local store and outbox producer for Android hotel workspaces.
///
/// Business writes and their outbound event are committed in one SQLite
/// transaction. Network delivery remains the responsibility of the existing
/// cloud/LAN sync runtimes, which provide leases, retries and acknowledgements.
class HotelWorkspaceRepository {
  HotelWorkspaceRepository(this._database);

  final AppDatabase _database;

  static const supportedEntityTypes = <String>{
    'hotel_property',
    'hotel_building',
    'hotel_floor',
    'hotel_room_type',
    'hotel_amenity',
    'hotel_tariff',
    'hotel_room',
    'hotel_guest',
    'hotel_reservation',
    'hotel_room_allocation',
    'hotel_housekeeping_task',
    'hotel_maintenance_request',
    'hotel_maintenance_work_order',
    'hotel_guest_folio',
    'hotel_folio_charge',
    'hotel_folio_payment',
  };

  Future<void> save({
    required String entityType,
    required String entityId,
    required String hotelId,
    required Map<String, Object?> payload,
  }) => saveMany(writes: [
    (
      entityType: entityType,
      entityId: entityId,
      hotelId: hotelId,
      payload: payload,
    ),
  ]);

  /// Commits related hotel snapshots and their outbox events atomically.
  /// Multi-room reservations use this so a reservation cannot be queued without
  /// its additional room assignments (or vice versa).
  Future<void> saveMany({required List<HotelWorkspaceWrite> writes}) async {
    if (writes.isEmpty) return;
    for (final write in writes) {
      _validate(write.entityType, write.entityId, write.hotelId, write.payload);
    }
    final now = DateTime.now().toUtc().millisecondsSinceEpoch;
    final db = await _database.database;
    await db.transaction((txn) async {
      for (final write in writes) {
        final uniqueFields = switch (write.entityType) {
          'hotel_room' => ['room_number'],
          'hotel_building' => ['name', 'code'],
          'hotel_room_type' => ['name', 'code'],
          'hotel_amenity' => ['name'],
          'hotel_tariff' => ['code'],
          _ => const <String>[],
        };
        for (final uniqueField in uniqueFields) {
          final candidate = write.payload[uniqueField]?.toString().trim();
          if (candidate == null || candidate.isEmpty) continue;
          final rows = await txn.query('hotel_sync_entities',
            columns: ['entity_id', 'payload_json'],
            where: 'entity_type = ? AND hotel_id = ? AND is_deleted = 0',
            whereArgs: [write.entityType, write.hotelId]);
          for (final row in rows) {
            if (row['entity_id'] == write.entityId) continue;
            final decoded = jsonDecode(row['payload_json'] as String);
            if (decoded is Map && decoded[uniqueField]?.toString().trim().toLowerCase() == candidate.toLowerCase()) {
              throw StateError('A record with this $uniqueField already exists in this hotel.');
            }
          }
        }
        if (write.entityType == 'hotel_floor') {
          final number = write.payload['floor_number']?.toString();
          final building = write.payload['building_id']?.toString();
          if (number != null && building != null) {
            final rows = await txn.query('hotel_sync_entities',
              columns: ['entity_id', 'payload_json'],
              where: "entity_type = 'hotel_floor' AND hotel_id = ? AND is_deleted = 0",
              whereArgs: [write.hotelId]);
            for (final row in rows) {
              if (row['entity_id'] == write.entityId) continue;
              final decoded = jsonDecode(row['payload_json'] as String);
              if (decoded is Map && decoded['building_id']?.toString() == building &&
                  decoded['floor_number']?.toString() == number) {
                throw StateError('This floor number is already used in the selected building.');
              }
            }
          }
        }
        final eventId = _newEventId();
        final snapshot = <String, Object?>{
          ...write.payload,
          'id': write.entityId,
          if (write.entityType == 'hotel_property') 'hotel_id': write.entityId,
          if (write.entityType != 'hotel_property') 'hotel_id': write.hotelId,
        };
        final encoded = jsonEncode(snapshot);
        await txn.insert('hotel_sync_entities', {
          'entity_type': write.entityType,
          'entity_id': write.entityId,
          'hotel_id': write.entityType == 'hotel_property' ? write.entityId : write.hotelId,
          'payload_json': encoded,
          'is_deleted': 0,
          'updated_at_utc_ms': now,
        }, conflictAlgorithm: ConflictAlgorithm.replace);
        await txn.insert('sync_queue', {
          'id': eventId,
          'entity_type': write.entityType,
          'entity_id': write.entityId,
          'operation': 'upsert',
          'payload_json': encoded,
          'idempotency_key': eventId,
          'status': 'pending',
          'attempt_count': 0,
          'created_at_utc_ms': now,
          'updated_at_utc_ms': now,
        });
      }
    });
  }

  /// Queues a reversible tombstone; financial/history records must be closed
  /// through their hotel lifecycle APIs rather than physically deleted.
  Future<void> deactivate({
    required String entityType,
    required String entityId,
    required String hotelId,
  }) async {
    if (!supportedEntityTypes.contains(entityType) ||
        entityId.trim().isEmpty || hotelId.trim().isEmpty) {
      throw ArgumentError('A supported hotel entity, entity ID and hotel ID are required.');
    }
    if (const {'hotel_folio_charge', 'hotel_folio_payment'}.contains(entityType)) {
      throw StateError('Folio financial records cannot be deleted; use the financial lifecycle.');
    }
    final db = await _database.database;
    final existing = await db.query('hotel_sync_entities',
      columns: ['payload_json'],
      where: 'entity_type = ? AND entity_id = ? AND hotel_id = ? AND is_deleted = 0',
      whereArgs: [entityType, entityId, hotelId], limit: 1);
    if (existing.isEmpty) return;
    final payload = jsonDecode(existing.single['payload_json'] as String);
    if (payload is! Map) throw const FormatException('Stored hotel snapshot is invalid.');
    final now = DateTime.now().toUtc().millisecondsSinceEpoch;
    final eventId = _newEventId();
    final encoded = jsonEncode(Map<String, Object?>.from(payload));
    await db.transaction((txn) async {
      await txn.update('hotel_sync_entities', {
        'is_deleted': 1, 'updated_at_utc_ms': now,
      }, where: 'entity_type = ? AND entity_id = ?',
        whereArgs: [entityType, entityId]);
      await txn.insert('sync_queue', {
        'id': eventId, 'entity_type': entityType, 'entity_id': entityId,
        'operation': 'delete', 'payload_json': encoded,
        'idempotency_key': eventId, 'status': 'pending',
        'attempt_count': 0, 'created_at_utc_ms': now,
        'updated_at_utc_ms': now,
      });
    });
  }

  /// Finds the locally mirrored hotel property for the signed-in restaurant.
  /// Used as an offline dashboard fallback; it never crosses tenant boundaries.
  Future<Map<String, Object?>?> getPropertyForRestaurant(String restaurantId) async {
    if (restaurantId.trim().isEmpty) return null;
    final db = await _database.database;
    final rows = await db.query('hotel_sync_entities',
      columns: ['payload_json'],
      where: "entity_type = 'hotel_property' AND is_deleted = 0",
      orderBy: 'updated_at_utc_ms DESC');
    for (final row in rows) {
      final decoded = jsonDecode(row['payload_json'] as String);
      if (decoded is Map && decoded['restaurant_id'] == restaurantId) {
        return Map<String, Object?>.from(decoded);
      }
    }
    return null;
  }

  /// Returns locally mirrored entities for one hotel and entity type.
  Future<List<Map<String, Object?>>> listForHotel({
    required String entityType,
    required String hotelId,
  }) async {
    if (!supportedEntityTypes.contains(entityType) || hotelId.trim().isEmpty) {
      throw ArgumentError('A supported entity type and hotel ID are required.');
    }
    final db = await _database.database;
    final rows = await db.query('hotel_sync_entities',
      columns: ['payload_json'],
      where: 'entity_type = ? AND hotel_id = ? AND is_deleted = 0',
      whereArgs: [entityType, hotelId],
      orderBy: 'updated_at_utc_ms DESC');
    return rows.map((row) {
      final decoded = jsonDecode(row['payload_json'] as String);
      if (decoded is! Map) throw const FormatException('Stored hotel snapshot is invalid.');
      return Map<String, Object?>.from(decoded);
    }).toList(growable: false);
  }

  Future<Map<String, Object?>?> get({
    required String entityType,
    required String entityId,
    required String hotelId,
  }) async {
    if (!supportedEntityTypes.contains(entityType)) {
      throw ArgumentError.value(entityType, 'entityType');
    }
    final db = await _database.database;
    final rows = await db.query('hotel_sync_entities',
      where: 'entity_type = ? AND entity_id = ? AND hotel_id = ? AND is_deleted = 0',
      whereArgs: [entityType, entityId, hotelId], limit: 1);
    if (rows.isEmpty) return null;
    final decoded = jsonDecode(rows.single['payload_json'] as String);
    if (decoded is! Map) throw const FormatException('Stored hotel snapshot is invalid.');
    return Map<String, Object?>.from(decoded);
  }

  void _validate(String type, String id, String hotelId, Map<String, Object?> payload) {
    if (!supportedEntityTypes.contains(type) || id.trim().isEmpty ||
        hotelId.trim().isEmpty || (payload['id'] != null && payload['id'] != id)) {
      throw const FormatException('Hotel entity identity or tenant is invalid.');
    }
    if (type != 'hotel_property' && payload['hotel_id'] != null &&
        payload['hotel_id'] != hotelId) {
      throw const FormatException('Hotel entity belongs to a different hotel.');
    }
  }

  String _newEventId() {
    final random = Random.secure();
    final bytes = List<int>.generate(16, (_) => random.nextInt(256));
    bytes[6] = (bytes[6] & 0x0f) | 0x40;
    bytes[8] = (bytes[8] & 0x3f) | 0x80;
    final hex = bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
    return '${hex.substring(0, 8)}-${hex.substring(8, 12)}-${hex.substring(12, 16)}-${hex.substring(16, 20)}-${hex.substring(20)}';
  }
}
