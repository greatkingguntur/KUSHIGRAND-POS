import 'dart:convert';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:sqflite/sqflite.dart';

import 'app_database.dart';

/// Durable, idempotent receiver for events delivered to the master device.
///
/// Receiving an event only stores it in the inbox. Domain changes are applied
/// by a separate processor so malformed or unsupported events cannot partially
/// mutate orders, payments, inventory, or kitchen state.
class SyncInboxRepository {
  SyncInboxRepository(this._database);

  final AppDatabase _database;

  static Object? _canonicalJsonValue(Object? value) {
    if (value is Map) {
      final keys = value.keys.map((key) => key.toString()).toList()..sort();
      return <String, Object?>{
        for (final key in keys) key: _canonicalJsonValue(value[key]),
      };
    }
    if (value is List) {
      return value.map(_canonicalJsonValue).toList(growable: false);
    }
    return value;
  }

  static String _encodeCanonical(Map<String, Object?> payload) =>
      jsonEncode(_canonicalJsonValue(payload));

  static String _newId() {
    final random = Random.secure();
    return List.generate(32, (_) => random.nextInt(16).toRadixString(16)).join();
  }

  /// Runs a catalogue read in the same transaction that verifies the
  /// terminal credential. This prevents a revoked device from passing a
  /// separate validation check and then reading data after revocation.
  Future<T?> _withPairedTerminal<T>({
    required String sourceDeviceId,
    required String pairingToken,
    required Future<T> Function(Transaction txn) read,
  }) async {
    final source = sourceDeviceId.trim();
    if (source.isEmpty || pairingToken.isEmpty) return null;
    final db = await _database.database;
    return db.transaction((txn) async {
      final rows = await txn.query('devices',
        columns: ['pairing_token_hash'],
        where: "id = ? AND device_role = 'terminal' AND is_active = 1",
        whereArgs: [source], limit: 1);
      if (rows.isEmpty) return null;
      final expected = rows.single['pairing_token_hash'] as String?;
      final actual = sha256.convert(utf8.encode(pairingToken)).toString();
      if (expected == null || expected != actual) return null;
      await txn.update('devices',
        {'last_seen_utc_ms': DateTime.now().toUtc().millisecondsSinceEpoch},
        where: 'id = ?', whereArgs: [source]);
      return read(txn);
    });
  }

  Future<bool> validatePairing({
    required String sourceDeviceId,
    required String pairingToken,
  }) async {
    final source = sourceDeviceId.trim();
    if (source.isEmpty || pairingToken.isEmpty) return false;
    final rows = await (await _database.database).query('devices',
      columns: ['pairing_token_hash'],
      where: "id = ? AND device_role = 'terminal' AND is_active = 1",
      whereArgs: [source], limit: 1);
    if (rows.isEmpty) return false;
    final expected = rows.single['pairing_token_hash'] as String?;
    if (expected == null) return false;
    final actual = sha256.convert(utf8.encode(pairingToken)).toString();
    return expected == actual;
  }

  Future<InboxReceipt> receive({
    required String sourceDeviceId,
    required String pairingToken,
    required String entityType,
    required String entityId,
    required String operation,
    required String idempotencyKey,
    required Map<String, Object?> payload,
    int? receivedAtUtcMs,
  }) async {
    final source = sourceDeviceId.trim();
    final type = entityType.trim();
    final entity = entityId.trim();
    final key = idempotencyKey.trim();
    if (source.isEmpty || pairingToken.isEmpty || type.isEmpty || entity.isEmpty || key.isEmpty) {
      throw ArgumentError('Source device, entity type, entity ID and idempotency key are required.');
    }
    if (operation != 'upsert' && operation != 'delete') {
      throw ArgumentError.value(operation, 'operation', 'Must be upsert or delete.');
    }
    if (payload.length > 500 || jsonEncode(payload).length > 1024 * 1024) {
      throw ArgumentError('Sync payload exceeds the supported size.');
    }
    final encoded = _encodeCanonical(payload);
    final now = receivedAtUtcMs ?? DateTime.now().toUtc().millisecondsSinceEpoch;
    final db = await _database.database;
    return db.transaction((txn) async {
      final deviceRows = await txn.query('devices',
        columns: ['pairing_token_hash'],
        where: "id = ? AND device_role = 'terminal' AND is_active = 1",
        whereArgs: [source], limit: 1);
      if (deviceRows.isEmpty) {
        throw StateError('Source device is not registered or has been revoked.');
      }
      final expectedDigest = deviceRows.single['pairing_token_hash'] as String?;
      final actualDigest = sha256.convert(utf8.encode(pairingToken)).toString();
      if (expectedDigest == null || expectedDigest != actualDigest) {
        throw StateError('Invalid terminal pairing credential.');
      }
      await txn.update('devices', {'last_seen_utc_ms': now},
        where: 'id = ?', whereArgs: [source]);
      // Idempotency is scoped to the authenticated source terminal. Two
      // terminals may legitimately generate the same local key.
      final scopedKey = '$source:$key';
      final existing = await txn.query('sync_inbox',
        where: 'idempotency_key = ?', whereArgs: [scopedKey], limit: 1);
      if (existing.isNotEmpty) {
        final row = existing.single;
        final sameEvent = row['source_device_id'] == source &&
            row['entity_type'] == type && row['entity_id'] == entity &&
            row['operation'] == operation && row['payload_json'] == encoded;
        if (!sameEvent) {
          throw StateError('Idempotency key conflict: this key was already used for a different event.');
        }
        return InboxReceipt(id: row['id'] as String, duplicate: true,
          status: row['status'] as String);
      }
      final id = _newId();
      await txn.insert('sync_inbox', {
        'id': id,
        'source_device_id': source,
        'entity_type': type,
        'entity_id': entity,
        'operation': operation,
        'payload_json': encoded,
        'idempotency_key': scopedKey,
        'status': 'received',
        'received_at_utc_ms': now,
      });
      return InboxReceipt(id: id, duplicate: false, status: 'received');
    });
  }

  /// Stores a page event already authenticated by the device-authenticated cloud API.
  /// The server sequence is the idempotency source; no LAN pairing secret is used.
  Future<InboxReceipt> receiveCloud({
    required String sourceDeviceId,
    required int sequenceId,
    required String entityType,
    required String entityId,
    required String operation,
    required Map<String, Object?> payload,
    String? idempotencyKey,
    int? receivedAtUtcMs,
  }) async {
    final source = sourceDeviceId.trim();
    final type = entityType.trim();
    final entity = entityId.trim();
    final sharedKey = idempotencyKey?.trim();
    if (source.isEmpty || sequenceId < 1 || type.isEmpty || entity.isEmpty ||
        (sharedKey != null && (sharedKey.length < 8 || sharedKey.length > 160))) {
      throw ArgumentError('Cloud source, sequence and entity identity are required.');
    }
    if (operation != 'upsert' && operation != 'delete' && operation != 'command') {
      throw ArgumentError.value(operation, 'operation', 'Must be upsert, delete or command.');
    }
    if (payload.length > 500 || jsonEncode(payload).length > 1024 * 1024) {
      throw ArgumentError('Cloud sync payload exceeds the supported size.');
    }
    final encoded = _encodeCanonical(payload);
    // Prefer the origin event identity so LAN and cloud copies converge on
    // the same inbox receipt. Sequence identity remains the safe fallback for
    // older feeds that do not carry the originating idempotency key.
    final scopedKey = '$source:${sharedKey ?? 'cloud:$sequenceId'}';
    final now = receivedAtUtcMs ?? DateTime.now().toUtc().millisecondsSinceEpoch;
    final db = await _database.database;
    return db.transaction((txn) async {
      final existing = await txn.query('sync_inbox',
        where: 'idempotency_key = ?', whereArgs: [scopedKey], limit: 1);
      if (existing.isNotEmpty) {
        final row = existing.single;
        final sameEvent = row['source_device_id'] == source &&
            row['entity_type'] == type &&
            row['entity_id'] == entity && row['operation'] == operation &&
            row['payload_json'] == encoded;
        if (!sameEvent) {
          throw StateError('Cloud sequence conflict: this sequence was already used for different content.');
        }
        // A LAN copy may have arrived first. Preserve its receipt and
        // attach the authoritative cloud sequence so entity-version checks
        // remain effective regardless of which transport delivered first.
        final previousVersion = row['remote_version'] as int?;
        if (previousVersion == null || sequenceId > previousVersion) {
          await txn.update('sync_inbox', {'remote_version': sequenceId},
            where: 'id = ?', whereArgs: [row['id']]);
        }
        return InboxReceipt(id: row['id'] as String, duplicate: true,
          status: row['status'] as String);
      }
      final id = _newId();
      await txn.insert('sync_inbox', {
        'id': id, 'source_device_id': source, 'source_kind': 'cloud',
        'entity_type': type, 'entity_id': entity, 'operation': operation,
        'payload_json': encoded, 'idempotency_key': scopedKey,
        'remote_version': sequenceId,
        'status': 'received', 'received_at_utc_ms': now,
      });
      return InboxReceipt(id: id, duplicate: false, status: 'received');
    });
  }

  Future<List<Map<String, Object?>>> getReceived({int limit = 50}) async {
    if (limit < 1 || limit > 500) {
      throw ArgumentError.value(limit, 'limit', 'Must be between 1 and 500.');
    }
    return (await _database.database).query('sync_inbox',
      where: "status = 'received'",
      orderBy: 'received_at_utc_ms ASC, id ASC',
      limit: limit);
  }

  Future<Map<String, Object?>?> getEventStatus({
    required String sourceDeviceId,
    required String idempotencyKey,
  }) async {
    final rows = await (await _database.database).query(
      'sync_inbox',
      columns: ['status', 'last_error'],
      where: 'idempotency_key = ?',
      whereArgs: ['${sourceDeviceId.trim()}:$idempotencyKey'],
      limit: 1,
    );
    return rows.isEmpty ? null : rows.single;
  }

  /// Master-authoritative kitchen routing catalogue, linked by shared menu SKU.
  Future<Map<String, Object?>?> getKitchenStationSnapshot({
    required String sourceDeviceId,
    required String pairingToken,
  }) => _withPairedTerminal(
    sourceDeviceId: sourceDeviceId,
    pairingToken: pairingToken,
    read: (txn) async {
      final stations = await txn.query('kitchen_stations',
        orderBy: 'sort_order ASC, name COLLATE NOCASE ASC');
      final assignments = await txn.rawQuery('''
        SELECT mi.sku, route.station_id, route.updated_at_utc_ms
        FROM menu_item_kitchen_stations route
        JOIN menu_items mi ON mi.id = route.menu_item_id
        WHERE mi.sku IS NOT NULL AND TRIM(mi.sku) != ''
        ORDER BY mi.sku COLLATE NOCASE
      ''');
      return {'stations': stations, 'assignments': assignments};
    },
  );

  /// Returns the master-owned menu modifier catalogue for paired terminals.
  Future<Map<String, Object?>?> getMenuCustomizationSnapshot({
    required String sourceDeviceId,
    required String pairingToken,
  }) => _withPairedTerminal(
    sourceDeviceId: sourceDeviceId,
    pairingToken: pairingToken,
    read: (txn) async {
      final groups = await txn.query('menu_modifier_groups', orderBy: 'id');
      final options = await txn.query('menu_modifier_options',
        orderBy: 'group_id, sort_order, id');
      final assignments = await txn.rawQuery('''
        SELECT mi.sku, mig.group_id, mig.sort_order
        FROM menu_item_modifier_groups mig
        JOIN menu_items mi ON mi.id = mig.menu_item_id
        WHERE mi.sku IS NOT NULL AND TRIM(mi.sku) != ''
        ORDER BY mi.sku, mig.sort_order, mig.group_id
      ''');
      return {'groups': groups, 'options': options, 'assignments': assignments};
    },
  );

  /// Master-authoritative ingredient definitions and recipes.
  Future<Map<String, Object?>?> getIngredientRecipeSnapshot({
    required String sourceDeviceId,
    required String pairingToken,
  }) => _withPairedTerminal(
    sourceDeviceId: sourceDeviceId,
    pairingToken: pairingToken,
    read: (txn) async {
      final ingredients = await txn.query('ingredients', orderBy: 'id');
      final menuSkus = await txn.rawQuery('''
        SELECT sku FROM menu_items
        WHERE sku IS NOT NULL AND TRIM(sku) != ''
        ORDER BY sku COLLATE NOCASE
      ''');
      final recipesWithoutSku = await txn.rawQuery('''
        SELECT rc.id FROM recipe_components rc
        JOIN menu_items mi ON mi.id = rc.menu_item_id
        WHERE mi.sku IS NULL OR TRIM(mi.sku) = ''
        LIMIT 1
      ''');
      if (recipesWithoutSku.isNotEmpty) {
        throw StateError('Every recipe-enabled menu item needs a SKU before it can synchronize.');
      }
      final recipes = await txn.rawQuery('''
        SELECT mi.sku, rc.id, rc.ingredient_id, rc.quantity_per_menu_unit_milli
        FROM recipe_components rc
        JOIN menu_items mi ON mi.id = rc.menu_item_id
        WHERE mi.sku IS NOT NULL AND TRIM(mi.sku) != ''
        ORDER BY mi.sku, rc.ingredient_id
      ''');
      return {
        'ingredients': ingredients,
        'menu_skus': menuSkus.map((row) => row['sku']).toList(),
        'recipes': recipes,
      };
    },
  );

  /// Full master-owned menu catalogue for paired billing/server terminals.
  Future<Map<String, Object?>?> getMenuCatalogueSnapshot({
    required String sourceDeviceId,
    required String pairingToken,
  }) => _withPairedTerminal(
    sourceDeviceId: sourceDeviceId,
    pairingToken: pairingToken,
    read: (txn) async {
      final categories = await txn.query('categories',
        columns: ['id', 'name', 'sort_order', 'is_active', 'created_at_utc_ms', 'updated_at_utc_ms'],
        orderBy: 'sort_order ASC, name COLLATE NOCASE ASC');
      final items = await txn.query('menu_items',
        columns: [
          'id', 'category_id', 'name', 'description', 'sku', 'price_paise',
          'tax_rate_basis_points', 'is_vegetarian', 'is_available', 'sort_order',
          'source_page', 'needs_review', 'created_at_utc_ms', 'updated_at_utc_ms',
        ],
        orderBy: 'sort_order ASC, name COLLATE NOCASE ASC');
      return {'categories': categories, 'items': items};
    },
  );

  Future<Map<String, int>> getStats() async {
    final rows = await (await _database.database).rawQuery(
      'SELECT status, COUNT(*) AS count FROM sync_inbox GROUP BY status');
    final result = <String, int>{'received': 0, 'processed': 0, 'rejected': 0};
    for (final row in rows) {
      result[row['status'] as String] = row['count'] as int;
    }
    return result;
  }
}

class InboxReceipt {
  const InboxReceipt({required this.id, required this.duplicate, required this.status});
  final String id;
  final bool duplicate;
  final String status;
}
