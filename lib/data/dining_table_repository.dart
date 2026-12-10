import 'dart:convert';
import 'dart:math';

import 'package:sqflite/sqflite.dart';

import 'app_database.dart';
import 'auth_repository.dart';

class DiningTableRepository {
  DiningTableRepository(this.database);
  final AppDatabase database;

  static String _id() => List.generate(32, (_) => Random.secure().nextInt(16).toRadixString(16)).join();
  static int _now() => DateTime.now().toUtc().millisecondsSinceEpoch;

  Future<void> _requireActive(Transaction txn, AuthSession actor) async {
    final rows = await txn.query('users', columns: ['is_active'], where: 'id = ?', whereArgs: [actor.user.id], limit: 1);
    if (rows.isEmpty || rows.single['is_active'] != 1) {
      throw const AuthException('Your account is inactive. Sign in again.');
    }
  }

  Future<void> _requireViewTables(Transaction txn, AuthSession actor) async {
    await _requireActive(txn, actor);
    if (!actor.can(PosPermission.viewTables)) {
      throw const AuthException('You do not have permission to view dining tables.');
    }
  }

  Future<void> _requireManage(Transaction txn, AuthSession actor) async {
    await _requireActive(txn, actor);
    if (!actor.can(PosPermission.manageTables)) {
      throw const AuthException('You do not have permission to manage dining tables.');
    }
  }

  Future<void> _auditAndQueue(Transaction txn, AuthSession actor, {
    required String action, required String entityType, required String entityId,
    required Map<String, Object?> payload, required String key,
  }) async {
    final now = _now();
    await txn.insert('audit_logs', {
      'id': _id(), 'actor_user_id': actor.user.id, 'action': action,
      'entity_type': entityType, 'entity_id': entityId,
      'details_json': jsonEncode(payload), 'created_at_utc_ms': now,
    });
    await txn.insert('sync_queue', {
      'id': _id(), 'entity_type': entityType, 'entity_id': entityId,
      'operation': 'upsert', 'payload_json': jsonEncode(payload),
      'idempotency_key': '$key:$entityId:$now', 'status': 'pending',
      'attempt_count': 0, 'created_at_utc_ms': now, 'updated_at_utc_ms': now,
    });
  }

  /// Renumbers active standard table names after a soft delete.
  /// Custom names are preserved and the deleted row is retained as a tombstone.
  Future<void> _renumberStandardTablesAfterDelete(
    Transaction txn, AuthSession actor, Map<String, Object?> deleted,
  ) async {
    final deletedId = deleted['id'] as String;
    final deletedName = deleted['name'] as String;
    if (!RegExp(r'^Table [0-9]+({required AuthSession actor}) async {
    final db = await database.database;
    return db.transaction((txn) async {
      await _requireViewTables(txn, actor);
      return txn.rawQuery("SELECT u.id, u.display_name FROM users u LEFT JOIN staff_role_overrides r ON r.user_id = u.id WHERE u.is_active = 1 AND (u.role = 'server' OR r.role = 'server') ORDER BY u.display_name COLLATE NOCASE");
    });
  }

  Future<List<Map<String, Object?>>> getSections({required AuthSession actor}) async {
    final db = await database.database;
    return db.transaction((txn) async {
      await _requireViewTables(txn, actor);
      return txn.query('dining_table_sections', where: 'is_active = 1', orderBy: 'sort_order, name');
    });
  }

  Future<String> saveSection({required AuthSession actor, String? id, required String name}) async {
    final clean = name.trim();
    if (clean.isEmpty) throw ArgumentError('Enter a floor or section name.');
    final db = await database.database;
    return db.transaction((txn) async {
      await _requireManage(txn, actor);
      final sectionId = id ?? _id(), now = _now();
      await txn.insert('dining_table_sections', {
        'id': sectionId, 'name': clean, 'sort_order': 0, 'is_active': 1,
        'created_at_utc_ms': now, 'updated_at_utc_ms': now,
      }, conflictAlgorithm: id == null ? ConflictAlgorithm.abort : ConflictAlgorithm.replace);
      await _auditAndQueue(txn, actor, action: 'dining_section_saved',
        entityType: 'dining_table_section', entityId: sectionId,
        payload: {'id': sectionId, 'name': clean, 'is_active': true}, key: 'dining-section');
      return sectionId;
    });
  }

  Future<List<Map<String, Object?>>> getTables({required AuthSession actor, String? sectionId}) async {
    final db = await database.database;
    return db.transaction((txn) async {
      await _requireViewTables(txn, actor);
      final rows = await txn.rawQuery('''
      SELECT t.id, t.name, t.capacity, t.is_active, t.sort_order,
        t.section_id, s.name AS section_name, t.operational_status, t.shape,
        t.position_x, t.position_y, t.assigned_server_user_id, server.display_name AS assigned_server_name, t.merge_group_id,
        o.id AS active_order_id, o.order_number AS active_order_number,
        o.total_paise AS active_order_total, o.payment_status,
        r.id AS reservation_id, r.guest_name AS reserved_guest,
        r.party_size AS reserved_party_size, r.reservation_at_utc_ms, r.status AS reservation_status
      FROM dining_tables t
      LEFT JOIN dining_table_sections s ON s.id = t.section_id
      LEFT JOIN users server ON server.id = t.assigned_server_user_id
      LEFT JOIN orders o ON
        (o.table_id = t.id OR (t.merge_group_id IS NOT NULL AND o.table_id IN
          (SELECT member.id FROM dining_tables member WHERE member.merge_group_id = t.merge_group_id)))
        AND o.status NOT IN ('completed', 'cancelled')
      LEFT JOIN dining_table_reservations r ON
        (r.table_id = t.id OR EXISTS (
          SELECT 1 FROM json_each(COALESCE(r.table_ids_json, '[]')) assigned
          WHERE assigned.value = t.id
        ))
        AND (r.status = 'seated' OR
          (r.status = 'booked' AND r.reservation_at_utc_ms BETWEEN ? AND ?))
      WHERE t.is_active = 1 AND (? IS NULL OR t.section_id = ?)
      GROUP BY t.id
      ORDER BY s.sort_order, t.sort_order, t.name
    ''', [_now() - 30 * 60 * 1000, _now() + 3 * 60 * 60 * 1000, sectionId, sectionId]);
      if (actor.can(PosPermission.viewBillAmounts)) return rows;
      return rows.map((row) {
        final safe = Map<String, Object?>.from(row);
        safe.remove('active_order_total');
        safe.remove('payment_status');
        return safe;
      }).toList();
    });
  }

  Future<String> saveTable({required AuthSession actor, String? id,
    required String name, required int capacity, String? sectionId,
    String shape = 'rectangle', double positionX = 0, double positionY = 0, String? assignedServerUserId}) async {
    final cleanName = name.trim();
    if (cleanName.isEmpty) throw ArgumentError('Enter a table name.');
    if (capacity < 1 || capacity > 50) throw ArgumentError('Capacity must be between 1 and 50.');
    if (!['rectangle', 'round', 'square'].contains(shape)) throw ArgumentError('Invalid table shape.');
    if (!positionX.isFinite || !positionY.isFinite || positionX < 0 || positionX > 1 || positionY < 0 || positionY > 1) {
      throw ArgumentError('Floor-plan positions must be between 0 and 1.');
    }
    final db = await database.database;
    return db.transaction((txn) async {
      await _requireManage(txn, actor);
      if (sectionId != null) {
        final section = await txn.query('dining_table_sections', columns: ['id'],
          where: 'id = ? AND is_active = 1', whereArgs: [sectionId], limit: 1);
        if (section.isEmpty) throw StateError('Selected floor or section is unavailable.');
      }
      // Names are globally unique, including soft-deleted rows. Reuse the
      // existing row/ID when a deleted table name is created again.
      final namedRows = id == null
          ? await txn.query('dining_tables', where: 'name = ?', whereArgs: [cleanName], limit: 1)
          : <Map<String, Object?>>[];
      final tableId = id ?? (namedRows.isNotEmpty ? namedRows.single['id'] as String : _id());
      final existing = await txn.query('dining_tables', where: 'id = ?', whereArgs: [tableId], limit: 1);
      final payload = <String, Object?>{
        'id': tableId, 'name': cleanName, 'capacity': capacity,
        'section_id': sectionId ?? 'default-main-floor', 'shape': shape,
        'position_x': positionX, 'position_y': positionY, 'assigned_server_user_id': assignedServerUserId, 'is_active': true,
      };
      if (existing.isEmpty) {
        await txn.insert('dining_tables', {
          'id': tableId, 'name': cleanName, 'capacity': capacity, 'is_active': 1,
          'sort_order': 0, 'section_id': sectionId ?? 'default-main-floor',
          'shape': shape, 'position_x': positionX, 'position_y': positionY,
          'assigned_server_user_id': assignedServerUserId, 'operational_status': 'ready',
        });
      } else {
        await txn.update('dining_tables', {
          'name': cleanName, 'capacity': capacity, 'section_id': sectionId,
          'shape': shape, 'position_x': positionX, 'position_y': positionY,
          'assigned_server_user_id': assignedServerUserId,
          'is_active': 1,
          'operational_status': 'ready',
        }, where: 'id = ?', whereArgs: [tableId]);
      }
      await _auditAndQueue(txn, actor,
        action: existing.isEmpty ? 'dining_table_created' : 'dining_table_updated',
        entityType: 'dining_table', entityId: tableId, payload: payload, key: 'dining-table');
      return tableId;
    });
  }

  Future<int> createTablesBulk({required AuthSession actor, required List<Map<String, Object?>> tables}) async {
    if (tables.isEmpty) throw ArgumentError('Configure at least one table.');
    final db = await database.database;
    return db.transaction((txn) async {
      await _requireManage(txn, actor);
      final names = <String>{};
      for (final table in tables) {
        final name = (table['name'] as String).trim();
        final capacity = table['capacity'] as int;
        final shape = table['shape'] as String;
        final x = table['position_x'] as double, y = table['position_y'] as double;
        if (name.isEmpty || !names.add(name.toLowerCase())) throw ArgumentError('Table names must be non-empty and unique.');
        if (capacity < 1 || capacity > 50) throw ArgumentError('Capacity must be between 1 and 50.');
        if (!['rectangle', 'round', 'square'].contains(shape)) throw ArgumentError('Invalid table shape.');
        if (!x.isFinite || !y.isFinite || x < 0 || x > 1 || y < 0 || y > 1) throw ArgumentError('Floor-plan positions must be between 0 and 1.');
      }
      final existing = await txn.query('dining_tables', columns: ['name'], where: 'is_active = 1');
      final existingNames = existing.map((row) => (row['name'] as String).toLowerCase()).toSet();
      final duplicates = names.intersection(existingNames);
      if (duplicates.isNotEmpty) throw StateError('Table name already exists: ${duplicates.first}. Choose a different prefix or starting number.');
      final sectionId = tables.first['section_id'] as String?;
      if (tables.any((t) => t['section_id'] != sectionId)) throw ArgumentError('Bulk-created tables must belong to one floor or section.');
      if (sectionId != null && sectionId != 'default-main-floor') {
        final section = await txn.query('dining_table_sections', columns: ['id'], where: 'id = ? AND is_active = 1', whereArgs: [sectionId], limit: 1);
        if (section.isEmpty) throw StateError('Selected floor or section is unavailable.');
      }
      for (final table in tables) {
        final name = (table['name'] as String).trim();
        final prior = await txn.query('dining_tables', where: 'name = ?', whereArgs: [name], limit: 1);
        final id = prior.isEmpty ? _id() : prior.single['id'] as String;
        final payload = <String, Object?>{
          'id': id, 'name': name, 'capacity': table['capacity'],
          'section_id': sectionId ?? 'default-main-floor',
          'shape': table['shape'], 'position_x': table['position_x'],
          'position_y': table['position_y'], 'assigned_server_user_id': null,
          'is_active': true,
        };
        final row = {
          'id': id, 'name': name, 'capacity': table['capacity'], 'is_active': 1,
          'sort_order': 0, 'section_id': sectionId ?? 'default-main-floor',
          'shape': table['shape'], 'position_x': table['position_x'],
          'position_y': table['position_y'], 'assigned_server_user_id': null,
          'operational_status': 'ready',
        };
        if (prior.isEmpty) {
          await txn.insert('dining_tables', row);
        } else {
          await txn.update('dining_tables', row, where: 'id = ?', whereArgs: [id]);
        }
        await _auditAndQueue(txn, actor, action: 'dining_table_created',
          entityType: 'dining_table', entityId: id, payload: payload, key: 'dining-table');
      }
      return tables.length;
    });
  }

  Future<void> assignServer({required AuthSession actor, required String tableId, String? serverUserId}) async {
    final db = await database.database;
    await db.transaction((txn) async {
      await _requireManage(txn, actor);
      final table = await txn.query('dining_tables', where: 'id = ?', whereArgs: [tableId], limit: 1);
      if (table.isEmpty) throw StateError('Dining table not found.');
      if (serverUserId != null) {
        final server = await txn.rawQuery("SELECT u.id FROM users u LEFT JOIN staff_role_overrides r ON r.user_id = u.id WHERE u.id = ? AND u.is_active = 1 AND (u.role = 'server' OR r.role = 'server')", [serverUserId]);
        if (server.isEmpty) throw StateError('Choose an active server account.');
      }
      await txn.update('dining_tables', {'assigned_server_user_id': serverUserId}, where: 'id = ?', whereArgs: [tableId]);
      await _auditAndQueue(txn, actor, action: 'dining_table_server_assigned', entityType: 'dining_table', entityId: tableId, payload: {'id': tableId, 'assigned_server_user_id': serverUserId}, key: 'dining-table-server');
    });
  }

  Future<void> mergeTables({required AuthSession actor, required String primaryTableId, required List<String> tableIds}) async {
    final ids = {...tableIds, primaryTableId};
    if (ids.length < 2) throw ArgumentError('Select at least two tables to merge.');
    final db = await database.database;
    await db.transaction((txn) async {
      await _requireManage(txn, actor);
      final placeholders = List.filled(ids.length, '?').join(',');
      final rows = await txn.rawQuery('SELECT id, is_active FROM dining_tables WHERE id IN ($placeholders)', ids.toList());
      if (rows.length != ids.length || rows.any((r) => r['is_active'] != 1)) throw StateError('All selected tables must exist and be active.');
      final existing = await txn.rawQuery('SELECT DISTINCT merge_group_id FROM dining_tables WHERE id IN ($placeholders) AND merge_group_id IS NOT NULL', ids.toList());
      if (existing.isNotEmpty) throw StateError('Split the existing table group before merging these tables.');
      final notReady = await txn.query('dining_tables', columns: ['id'],
        where: "id IN ($placeholders) AND operational_status != 'ready'", whereArgs: ids.toList(), limit: 1);
      if (notReady.isNotEmpty) throw StateError('Only clean, available tables can be merged.');
      final activeOrders = await txn.query('orders', columns: ['id'],
        where: "table_id IN ($placeholders) AND status NOT IN ('completed','cancelled')",
        whereArgs: ids.toList(), limit: 1);
      if (activeOrders.isNotEmpty) throw StateError('Complete or transfer active orders before merging tables.');
      final reservationIds = ids.toList();
      final reservations = await txn.rawQuery("""
        SELECT id FROM dining_table_reservations
        WHERE status IN ('booked','seated') AND (
          table_id IN ($placeholders) OR EXISTS (
            SELECT 1 FROM json_each(COALESCE(table_ids_json, '[]')) assigned
            WHERE assigned.value IN ($placeholders)
          )
        ) LIMIT 1
      """, [...reservationIds, ...reservationIds]);
      if (reservations.isNotEmpty) throw StateError('Cancel, complete or reassign reservations before merging tables.');
      final groupId = _id(), now = _now();
      await txn.insert('dining_table_groups', {'id': groupId, 'primary_table_id': primaryTableId, 'name': null, 'created_by_user_id': actor.user.id, 'created_at_utc_ms': now, 'updated_at_utc_ms': now});
      await txn.update('dining_tables', {'merge_group_id': groupId}, where: 'id IN ($placeholders)', whereArgs: ids.toList());
      for (final id in ids) { await _auditAndQueue(txn, actor, action: 'dining_table_merged', entityType: 'dining_table', entityId: id, payload: {'id': id, 'merge_group_id': groupId, 'primary_table_id': primaryTableId}, key: 'dining-table-merge'); }
    });
  }

  Future<void> splitTableGroup({required AuthSession actor, required String tableId}) async {
    final db = await database.database;
    await db.transaction((txn) async {
      await _requireManage(txn, actor);
      final rows = await txn.query('dining_tables', columns: ['merge_group_id'], where: 'id = ?', whereArgs: [tableId], limit: 1);
      if (rows.isEmpty) throw StateError('Dining table not found.');
      final groupId = rows.single['merge_group_id'] as String?;
      if (groupId == null) throw StateError('This table is not part of a merged group.');
      final members = await txn.query('dining_tables', columns: ['id'], where: 'merge_group_id = ?', whereArgs: [groupId]);
      await txn.update('dining_tables', {'merge_group_id': null}, where: 'merge_group_id = ?', whereArgs: [groupId]);
      await txn.delete('dining_table_groups', where: 'id = ?', whereArgs: [groupId]);
      for (final member in members) { final id = member['id'] as String; await _auditAndQueue(txn, actor, action: 'dining_table_split', entityType: 'dining_table', entityId: id, payload: {'id': id, 'merge_group_id': null}, key: 'dining-table-split'); }
    });
  }

  /// Soft-deletes a table so other terminals can receive the tombstone.
  /// Active orders, reservations, and merged groups must be resolved first.
  /// Soft-deletes a table so other terminals can receive the tombstone.
  /// Active orders, reservations, and merged groups must be resolved first.
  Future<void> deleteTable({required AuthSession actor, required String tableId}) async {
    final db = await database.database;
    await db.transaction((txn) async {
      await _requireManage(txn, actor);
      final rows = await txn.query('dining_tables', where: 'id = ?', whereArgs: [tableId], limit: 1);
      if (rows.isEmpty || rows.single['is_active'] != 1) throw StateError('Dining table not found.');
      final groupId = rows.single['merge_group_id'] as String?;
      if (groupId != null) throw StateError('Split the merged table group before deleting a table.');
      final occupied = await txn.query('orders', columns: ['id'], where: "table_id = ? AND status NOT IN ('completed','cancelled')", whereArgs: [tableId], limit: 1);
      if (occupied.isNotEmpty) throw StateError('Complete or transfer the active order before deleting this table.');
      final reserved = await txn.rawQuery("""
        SELECT id FROM dining_table_reservations WHERE status IN ('booked','seated') AND (
          table_id = ? OR EXISTS (SELECT 1 FROM json_each(COALESCE(table_ids_json, '[]')) assigned WHERE assigned.value = ?)
        ) LIMIT 1
      """, [tableId, tableId]);
      if (reserved.isNotEmpty) throw StateError('Cancel or complete the active reservation before deleting this table.');
      await txn.update('dining_tables', {'is_active': 0}, where: 'id = ?', whereArgs: [tableId]);
      await _renumberStandardTablesAfterDelete(txn, actor, rows.single);
    });
  }

  Future<void> setTableActive({required AuthSession actor, required String tableId, required bool active}) async {
    final db = await database.database;
    await db.transaction((txn) async {
      await _requireManage(txn, actor);
      final rows = await txn.query('dining_tables', where: 'id = ?', whereArgs: [tableId], limit: 1);
      if (rows.isEmpty) throw StateError('Dining table not found.');
      if (!active) {
        final groupId = rows.single['merge_group_id'] as String?;
        final occupied = await txn.rawQuery("""
          SELECT id FROM orders WHERE status NOT IN ('completed','cancelled')
            AND table_id IN (SELECT id FROM dining_tables WHERE id = ? OR (? IS NOT NULL AND merge_group_id = ?))
          LIMIT 1
        """, [tableId, groupId, groupId]);
        if (occupied.isNotEmpty) throw StateError('Complete or transfer the merged group order before deactivating this table.');
        final reserved = await txn.rawQuery("""
          SELECT id FROM dining_table_reservations
          WHERE status IN ('booked','seated') AND (
            table_id IN (SELECT id FROM dining_tables WHERE id = ? OR (? IS NOT NULL AND merge_group_id = ?))
            OR EXISTS (
              SELECT 1 FROM json_each(COALESCE(table_ids_json, '[]')) assigned
              WHERE assigned.value IN (
                SELECT id FROM dining_tables WHERE id = ? OR (? IS NOT NULL AND merge_group_id = ?)
              )
            )
          ) LIMIT 1
        """, [tableId, groupId, groupId, tableId, groupId, groupId]);
        if (reserved.isNotEmpty) throw StateError('Cancel or complete the merged group reservation before deactivating this table.');
      }
      await txn.update('dining_tables', {'is_active': active ? 1 : 0}, where: 'id = ?', whereArgs: [tableId]);
      await _auditAndQueue(txn, actor, action: active ? 'dining_table_activated' : 'dining_table_deactivated',
        entityType: 'dining_table', entityId: tableId, payload: {'id': tableId, 'is_active': active}, key: 'dining-table');
    });
  }

  Future<void> setOperationalStatus({required AuthSession actor, required String tableId, required String status}) async {
    if (!['ready', 'cleaning', 'blocked'].contains(status)) throw ArgumentError('Invalid table status.');
    final db = await database.database;
    await db.transaction((txn) async {
      await _requireManage(txn, actor);
      final table = await txn.query('dining_tables', where: 'id = ?', whereArgs: [tableId], limit: 1);
      if (table.isEmpty) throw StateError('Dining table not found.');
      if (status != 'ready') {
        final groupId = table.single['merge_group_id'] as String?;
        final occupied = await txn.rawQuery("""
          SELECT id FROM orders WHERE status NOT IN ('completed','cancelled')
            AND table_id IN (SELECT id FROM dining_tables WHERE id = ? OR (? IS NOT NULL AND merge_group_id = ?))
          LIMIT 1
        """, [tableId, groupId, groupId]);
        if (occupied.isNotEmpty) throw StateError('An active order is attached to this table group. Complete or transfer it first.');
        final reserved = await txn.rawQuery("""
          SELECT id FROM dining_table_reservations
          WHERE status IN ('booked','seated') AND (
            table_id IN (SELECT id FROM dining_tables WHERE id = ? OR (? IS NOT NULL AND merge_group_id = ?))
            OR EXISTS (
              SELECT 1 FROM json_each(COALESCE(table_ids_json, '[]')) assigned
              WHERE assigned.value IN (
                SELECT id FROM dining_tables WHERE id = ? OR (? IS NOT NULL AND merge_group_id = ?)
              )
            )
          ) LIMIT 1
        """, [tableId, groupId, groupId, tableId, groupId, groupId]);
        if (reserved.isNotEmpty) throw StateError('A reservation is attached to this table group. Complete or reassign it first.');
      }
      await txn.update('dining_tables', {'operational_status': status}, where: 'id = ?', whereArgs: [tableId]);
      await _auditAndQueue(txn, actor, action: 'dining_table_status_changed',
        entityType: 'dining_table', entityId: tableId, payload: {'id': tableId, 'operational_status': status}, key: 'dining-table-status');
    });
  }

  Future<void> transferActiveOrder({required AuthSession actor, required String fromTableId, required String toTableId}) async {
    if (fromTableId == toTableId) throw ArgumentError('Choose a different destination table.');
    final db = await database.database;
    await db.transaction((txn) async {
      await _requireManage(txn, actor);
      final sourceTable = await txn.query('dining_tables', where: 'id = ?', whereArgs: [fromTableId], limit: 1);
      final destination = await txn.query('dining_tables', where: "id = ? AND is_active = 1 AND operational_status = 'ready'",
        whereArgs: [toTableId], limit: 1);
      if (sourceTable.isEmpty || destination.isEmpty) throw StateError('Source or destination table is unavailable.');
      final sourceGroup = sourceTable.single['merge_group_id'] as String?;
      final destinationGroup = destination.single['merge_group_id'] as String?;
      if (destinationGroup != null) {
        final unavailableMember = await txn.query('dining_tables', columns: ['id'],
          where: "merge_group_id = ? AND (is_active != 1 OR operational_status != 'ready')",
          whereArgs: [destinationGroup], limit: 1);
        if (unavailableMember.isNotEmpty) throw StateError('Every table in the destination group must be active and ready.');
      }
      final sourceOrders = await txn.rawQuery("""
        SELECT o.* FROM orders o WHERE o.status NOT IN ('completed','cancelled')
          AND o.table_id IN (SELECT id FROM dining_tables WHERE id = ? OR (? IS NOT NULL AND merge_group_id = ?))
        LIMIT 2
      """, [fromTableId, sourceGroup, sourceGroup]);
      if (sourceOrders.length != 1) throw StateError(sourceOrders.isEmpty ? 'No active order to transfer.' : 'Multiple active orders found; transfer is blocked for safety.');
      final occupied = await txn.rawQuery("""
        SELECT o.id FROM orders o WHERE o.status NOT IN ('completed','cancelled')
          AND o.table_id IN (SELECT id FROM dining_tables WHERE id = ? OR (? IS NOT NULL AND merge_group_id = ?))
        LIMIT 1
      """, [toTableId, destinationGroup, destinationGroup]);
      if (occupied.isNotEmpty) throw StateError('Destination table group is already occupied.');
      final destinationPrimary = destinationGroup == null ? toTableId :
        (await txn.query('dining_table_groups', columns: ['primary_table_id'], where: 'id = ?', whereArgs: [destinationGroup], limit: 1)).first['primary_table_id'] as String;
      final now = _now(), orderId = sourceOrders.single['id'] as String;
      await txn.update('orders', {'table_id': destinationPrimary, 'updated_at_utc_ms': now}, where: 'id = ?', whereArgs: [orderId]);
      await _auditAndQueue(txn, actor, action: 'dining_order_transferred',
        entityType: 'order', entityId: orderId,
        payload: {'id': orderId, 'from_table_id': fromTableId, 'table_id': destinationPrimary, 'updated_at_utc_ms': now},
        key: 'dining-order-transfer');
    });
  }

  Future<String> createReservation({required AuthSession actor, required String idempotencyKey,
    required String guestName, String? guestPhone, required int partySize,
    required DateTime reservationAt, int durationMinutes = 90, String? tableId,
    List<String>? tableIds, String? notes}) async {
    final guest = guestName.trim();
    if (guest.isEmpty) throw ArgumentError('Guest name is required.');
    if (partySize < 1 || partySize > 50) throw ArgumentError('Party size must be between 1 and 50.');
    if (reservationAt.isBefore(DateTime.now().subtract(const Duration(minutes: 5)))) throw ArgumentError('Reservation time must be in the future.');
    if (durationMinutes < 15 || durationMinutes > 720) throw ArgumentError('Duration must be between 15 and 720 minutes.');
    if (idempotencyKey.trim().isEmpty) throw ArgumentError('Reservation request key is required.');
    final selectedIds = <String>{...?tableIds, if (tableId != null) tableId}.toList();
    final db = await database.database;
    return db.transaction((txn) async {
      await _requireManage(txn, actor);
      final prior = await txn.query('dining_table_reservations', where: 'idempotency_key = ?', whereArgs: [idempotencyKey], limit: 1);
      if (prior.isNotEmpty) return prior.single['id'] as String;
      var primaryTableId = selectedIds.isEmpty ? null : selectedIds.first;
      if (selectedIds.isNotEmpty) {
        final placeholders = List.filled(selectedIds.length, '?').join(',');
        final selected = await txn.rawQuery(
          "SELECT id, capacity FROM dining_tables WHERE id IN ($placeholders) AND is_active = 1 AND operational_status = 'ready'",
          selectedIds);
        if (selected.length != selectedIds.length) throw StateError('One or more selected tables are unavailable.');
        final selectedPlaceholders = List.filled(selectedIds.length, '?').join(',');
        final occupied = await txn.rawQuery('''
          SELECT id FROM orders
          WHERE status NOT IN ('completed', 'cancelled')
            AND table_id IN (
              SELECT id FROM dining_tables
              WHERE id IN ($selectedPlaceholders)
                OR merge_group_id IN (
                  SELECT merge_group_id FROM dining_tables
                  WHERE id IN ($selectedPlaceholders) AND merge_group_id IS NOT NULL
                )
            )
          LIMIT 1
        ''', [...selectedIds, ...selectedIds]);
        if (occupied.isNotEmpty) {
          throw StateError('One or more selected tables already have an active order.');
        }
        final capacity = selected.fold<int>(0, (sum, row) => sum + (row['capacity'] as int));
        if (capacity < partySize) throw StateError('Selected tables seat $capacity guests, but this reservation needs $partySize. Select another table.');
        final start = reservationAt.toUtc().millisecondsSinceEpoch;
        final end = start + durationMinutes * 60000;
        final overlapping = await txn.query('dining_table_reservations',
          columns: ['id', 'table_id', 'table_ids_json'],
          where: "status IN ('booked', 'seated') AND reservation_at_utc_ms < ? AND reservation_at_utc_ms + duration_minutes * 60000 > ?",
          whereArgs: [end, start]);
        for (final reservation in overlapping) {
          final assigned = <String>{
            if (reservation['table_id'] != null) reservation['table_id'] as String,
            ...((jsonDecode(reservation['table_ids_json'] as String? ?? '[]') as List).whereType<String>()),
          };
          if (assigned.intersection(selectedIds.toSet()).isNotEmpty) {
            throw StateError('One of the selected tables already has a reservation at that time.');
          }
        }
      }
      final id = _id(), now = _now(), at = reservationAt.toUtc().millisecondsSinceEpoch;
      final tableIdsJson = jsonEncode(selectedIds);
      final payload = {'id': id, 'guest_name': guest, 'guest_phone': guestPhone?.trim(),
        'party_size': partySize, 'reservation_at_utc_ms': at, 'duration_minutes': durationMinutes,
        'status': 'booked', 'table_id': primaryTableId, 'table_ids_json': tableIdsJson,
        'notes': notes?.trim(), 'idempotency_key': idempotencyKey};
      await txn.insert('dining_table_reservations', {
        ...payload, 'created_by_user_id': actor.user.id, 'created_at_utc_ms': now, 'updated_at_utc_ms': now,
      });
      await _auditAndQueue(txn, actor, action: 'table_reservation_created',
        entityType: 'dining_table_reservation', entityId: id, payload: payload, key: 'table-reservation');
      return id;
    });
  }

  Future<List<Map<String, Object?>>> getReservations({required AuthSession actor, DateTime? from, DateTime? to}) async {
    final db = await database.database;
    await db.transaction((txn) async {
      await _requireActive(txn, actor);
      if (!actor.can(PosPermission.viewTables)) {
        throw const AuthException('You do not have permission to view reservations.');
      }
    });
    final start = (from ?? DateTime.now()).toUtc().millisecondsSinceEpoch;
    final end = (to ?? DateTime.now().add(const Duration(days: 7))).toUtc().millisecondsSinceEpoch;
    final rows = await db.query('dining_table_reservations',
      where: 'reservation_at_utc_ms BETWEEN ? AND ?', whereArgs: [start, end],
      orderBy: 'reservation_at_utc_ms');
    final result = <Map<String, Object?>>[];
    for (final row in rows) {
      final ids = <String>{
        if (row['table_id'] != null) row['table_id'] as String,
        ...((jsonDecode(row['table_ids_json'] as String? ?? '[]') as List).whereType<String>()),
      }.toList();
      var names = <String>[];
      if (ids.isNotEmpty) {
        final placeholders = List.filled(ids.length, '?').join(',');
        final assigned = await db.rawQuery(
          'SELECT name FROM dining_tables WHERE id IN ($placeholders) ORDER BY name', ids);
        names = assigned.map((item) => item['name'] as String).toList();
      }
      result.add({...row, 'table_ids': ids, 'table_names': names, 'table_name': names.join(', ')});
    }
    return result;
  }

  Future<void> updateReservationStatus({required AuthSession actor, required String reservationId, required String status}) async {
    if (!['seated', 'completed', 'cancelled', 'no_show'].contains(status)) throw ArgumentError('Invalid reservation status.');
    final db = await database.database;
    await db.transaction((txn) async {
      await _requireManage(txn, actor);
      final allowedCurrentStatuses = status == 'seated'
          ? ['booked'] : (status == 'completed' ? ['seated'] : ['booked']);
      final rows = await txn.query('dining_table_reservations',
        where: "id = ? AND status IN (${List.filled(allowedCurrentStatuses.length, '?').join(',')})",
        whereArgs: [reservationId, ...allowedCurrentStatuses], limit: 1);
      if (rows.isEmpty) throw StateError('Reservation cannot transition to $status from its current status.');
      final now = _now();
      await txn.update('dining_table_reservations', {'status': status, 'updated_at_utc_ms': now},
        where: 'id = ?', whereArgs: [reservationId]);
      await _auditAndQueue(txn, actor, action: 'table_reservation_$status',
        entityType: 'dining_table_reservation', entityId: reservationId,
        payload: {'id': reservationId, 'status': status, 'updated_at_utc_ms': now}, key: 'table-reservation-status');
    });
  }

  Future<List<Map<String, Object?>>> getAvailableTables({required AuthSession actor}) async {
    final db = await database.database;
    return db.transaction((txn) async {
      await _requireActive(txn, actor);
      if (!actor.can(PosPermission.viewTables)) {
        throw const AuthException('You do not have permission to view available tables.');
      }
      final now = _now();
      final walkInWindowEnd = now + 90 * 60 * 1000;
      return txn.rawQuery("""
      SELECT t.id, t.name, t.capacity FROM dining_tables t
      WHERE t.is_active = 1 AND t.operational_status = 'ready'
        AND NOT EXISTS (
          SELECT 1 FROM orders o WHERE o.status NOT IN ('completed','cancelled')
            AND o.table_id IN (SELECT member.id FROM dining_tables selected
              JOIN dining_tables member ON member.id = selected.id
                OR (selected.merge_group_id IS NOT NULL AND member.merge_group_id = selected.merge_group_id)
              WHERE selected.id = t.id)
        )
        AND NOT EXISTS (
          SELECT 1 FROM dining_table_reservations r
          WHERE (r.status = 'seated'
            OR (r.status = 'booked'
              AND r.reservation_at_utc_ms < ?
              AND r.reservation_at_utc_ms + r.duration_minutes * 60000 > ?))
            AND (
              r.table_id IN (SELECT member.id FROM dining_tables selected
                JOIN dining_tables member ON member.id = selected.id
                  OR (selected.merge_group_id IS NOT NULL AND member.merge_group_id = selected.merge_group_id)
                WHERE selected.id = t.id)
              OR EXISTS (
                SELECT 1 FROM json_each(COALESCE(r.table_ids_json, '[]')) assigned
                WHERE assigned.value IN (SELECT member.id FROM dining_tables selected
                  JOIN dining_tables member ON member.id = selected.id
                    OR (selected.merge_group_id IS NOT NULL AND member.merge_group_id = selected.merge_group_id)
                  WHERE selected.id = t.id)
              )
            )
        )
      ORDER BY t.sort_order, t.name
    """, [walkInWindowEnd, now]);
    });
  }
}
, caseSensitive: false).hasMatch(deletedName)) {
      await _auditAndQueue(txn, actor, action: 'dining_table_deleted',
        entityType: 'dining_table', entityId: deletedId,
        payload: {'id': deletedId, 'is_active': false}, key: 'dining-table-delete');
      return;
    }
    final tombstoneName = '__deleted_table__$deletedId';
    await txn.update('dining_tables', {'name': tombstoneName}, where: 'id = ?', whereArgs: [deletedId]);
    await _auditAndQueue(txn, actor, action: 'dining_table_deleted',
      entityType: 'dining_table', entityId: deletedId,
      payload: {'id': deletedId, 'name': tombstoneName, 'is_active': false}, key: 'dining-table-delete');
    final rows = await txn.query('dining_tables', where: 'is_active = 1', orderBy: 'sort_order, id');
    final standardRows = rows.where((row) => RegExp(r'^Table ([0-9]+)({required AuthSession actor}) async {
    final db = await database.database;
    return db.transaction((txn) async {
      await _requireViewTables(txn, actor);
      return txn.rawQuery("SELECT u.id, u.display_name FROM users u LEFT JOIN staff_role_overrides r ON r.user_id = u.id WHERE u.is_active = 1 AND (u.role = 'server' OR r.role = 'server') ORDER BY u.display_name COLLATE NOCASE");
    });
  }

  Future<List<Map<String, Object?>>> getSections({required AuthSession actor}) async {
    final db = await database.database;
    return db.transaction((txn) async {
      await _requireViewTables(txn, actor);
      return txn.query('dining_table_sections', where: 'is_active = 1', orderBy: 'sort_order, name');
    });
  }

  Future<String> saveSection({required AuthSession actor, String? id, required String name}) async {
    final clean = name.trim();
    if (clean.isEmpty) throw ArgumentError('Enter a floor or section name.');
    final db = await database.database;
    return db.transaction((txn) async {
      await _requireManage(txn, actor);
      final sectionId = id ?? _id(), now = _now();
      await txn.insert('dining_table_sections', {
        'id': sectionId, 'name': clean, 'sort_order': 0, 'is_active': 1,
        'created_at_utc_ms': now, 'updated_at_utc_ms': now,
      }, conflictAlgorithm: id == null ? ConflictAlgorithm.abort : ConflictAlgorithm.replace);
      await _auditAndQueue(txn, actor, action: 'dining_section_saved',
        entityType: 'dining_table_section', entityId: sectionId,
        payload: {'id': sectionId, 'name': clean, 'is_active': true}, key: 'dining-section');
      return sectionId;
    });
  }

  Future<List<Map<String, Object?>>> getTables({required AuthSession actor, String? sectionId}) async {
    final db = await database.database;
    return db.transaction((txn) async {
      await _requireViewTables(txn, actor);
      final rows = await txn.rawQuery('''
      SELECT t.id, t.name, t.capacity, t.is_active, t.sort_order,
        t.section_id, s.name AS section_name, t.operational_status, t.shape,
        t.position_x, t.position_y, t.assigned_server_user_id, server.display_name AS assigned_server_name, t.merge_group_id,
        o.id AS active_order_id, o.order_number AS active_order_number,
        o.total_paise AS active_order_total, o.payment_status,
        r.id AS reservation_id, r.guest_name AS reserved_guest,
        r.party_size AS reserved_party_size, r.reservation_at_utc_ms, r.status AS reservation_status
      FROM dining_tables t
      LEFT JOIN dining_table_sections s ON s.id = t.section_id
      LEFT JOIN users server ON server.id = t.assigned_server_user_id
      LEFT JOIN orders o ON
        (o.table_id = t.id OR (t.merge_group_id IS NOT NULL AND o.table_id IN
          (SELECT member.id FROM dining_tables member WHERE member.merge_group_id = t.merge_group_id)))
        AND o.status NOT IN ('completed', 'cancelled')
      LEFT JOIN dining_table_reservations r ON
        (r.table_id = t.id OR EXISTS (
          SELECT 1 FROM json_each(COALESCE(r.table_ids_json, '[]')) assigned
          WHERE assigned.value = t.id
        ))
        AND (r.status = 'seated' OR
          (r.status = 'booked' AND r.reservation_at_utc_ms BETWEEN ? AND ?))
      WHERE t.is_active = 1 AND (? IS NULL OR t.section_id = ?)
      GROUP BY t.id
      ORDER BY s.sort_order, t.sort_order, t.name
    ''', [_now() - 30 * 60 * 1000, _now() + 3 * 60 * 60 * 1000, sectionId, sectionId]);
      if (actor.can(PosPermission.viewBillAmounts)) return rows;
      return rows.map((row) {
        final safe = Map<String, Object?>.from(row);
        safe.remove('active_order_total');
        safe.remove('payment_status');
        return safe;
      }).toList();
    });
  }

  Future<String> saveTable({required AuthSession actor, String? id,
    required String name, required int capacity, String? sectionId,
    String shape = 'rectangle', double positionX = 0, double positionY = 0, String? assignedServerUserId}) async {
    final cleanName = name.trim();
    if (cleanName.isEmpty) throw ArgumentError('Enter a table name.');
    if (capacity < 1 || capacity > 50) throw ArgumentError('Capacity must be between 1 and 50.');
    if (!['rectangle', 'round', 'square'].contains(shape)) throw ArgumentError('Invalid table shape.');
    if (!positionX.isFinite || !positionY.isFinite || positionX < 0 || positionX > 1 || positionY < 0 || positionY > 1) {
      throw ArgumentError('Floor-plan positions must be between 0 and 1.');
    }
    final db = await database.database;
    return db.transaction((txn) async {
      await _requireManage(txn, actor);
      if (sectionId != null) {
        final section = await txn.query('dining_table_sections', columns: ['id'],
          where: 'id = ? AND is_active = 1', whereArgs: [sectionId], limit: 1);
        if (section.isEmpty) throw StateError('Selected floor or section is unavailable.');
      }
      // Names are globally unique, including soft-deleted rows. Reuse the
      // existing row/ID when a deleted table name is created again.
      final namedRows = id == null
          ? await txn.query('dining_tables', where: 'name = ?', whereArgs: [cleanName], limit: 1)
          : <Map<String, Object?>>[];
      final tableId = id ?? (namedRows.isNotEmpty ? namedRows.single['id'] as String : _id());
      final existing = await txn.query('dining_tables', where: 'id = ?', whereArgs: [tableId], limit: 1);
      final payload = <String, Object?>{
        'id': tableId, 'name': cleanName, 'capacity': capacity,
        'section_id': sectionId ?? 'default-main-floor', 'shape': shape,
        'position_x': positionX, 'position_y': positionY, 'assigned_server_user_id': assignedServerUserId, 'is_active': true,
      };
      if (existing.isEmpty) {
        await txn.insert('dining_tables', {
          'id': tableId, 'name': cleanName, 'capacity': capacity, 'is_active': 1,
          'sort_order': 0, 'section_id': sectionId ?? 'default-main-floor',
          'shape': shape, 'position_x': positionX, 'position_y': positionY,
          'assigned_server_user_id': assignedServerUserId, 'operational_status': 'ready',
        });
      } else {
        await txn.update('dining_tables', {
          'name': cleanName, 'capacity': capacity, 'section_id': sectionId,
          'shape': shape, 'position_x': positionX, 'position_y': positionY,
          'assigned_server_user_id': assignedServerUserId,
          'is_active': 1,
          'operational_status': 'ready',
        }, where: 'id = ?', whereArgs: [tableId]);
      }
      await _auditAndQueue(txn, actor,
        action: existing.isEmpty ? 'dining_table_created' : 'dining_table_updated',
        entityType: 'dining_table', entityId: tableId, payload: payload, key: 'dining-table');
      return tableId;
    });
  }

  Future<int> createTablesBulk({required AuthSession actor, required List<Map<String, Object?>> tables}) async {
    if (tables.isEmpty) throw ArgumentError('Configure at least one table.');
    final db = await database.database;
    return db.transaction((txn) async {
      await _requireManage(txn, actor);
      final names = <String>{};
      for (final table in tables) {
        final name = (table['name'] as String).trim();
        final capacity = table['capacity'] as int;
        final shape = table['shape'] as String;
        final x = table['position_x'] as double, y = table['position_y'] as double;
        if (name.isEmpty || !names.add(name.toLowerCase())) throw ArgumentError('Table names must be non-empty and unique.');
        if (capacity < 1 || capacity > 50) throw ArgumentError('Capacity must be between 1 and 50.');
        if (!['rectangle', 'round', 'square'].contains(shape)) throw ArgumentError('Invalid table shape.');
        if (!x.isFinite || !y.isFinite || x < 0 || x > 1 || y < 0 || y > 1) throw ArgumentError('Floor-plan positions must be between 0 and 1.');
      }
      final existing = await txn.query('dining_tables', columns: ['name'], where: 'is_active = 1');
      final existingNames = existing.map((row) => (row['name'] as String).toLowerCase()).toSet();
      final duplicates = names.intersection(existingNames);
      if (duplicates.isNotEmpty) throw StateError('Table name already exists: ${duplicates.first}. Choose a different prefix or starting number.');
      final sectionId = tables.first['section_id'] as String?;
      if (tables.any((t) => t['section_id'] != sectionId)) throw ArgumentError('Bulk-created tables must belong to one floor or section.');
      if (sectionId != null && sectionId != 'default-main-floor') {
        final section = await txn.query('dining_table_sections', columns: ['id'], where: 'id = ? AND is_active = 1', whereArgs: [sectionId], limit: 1);
        if (section.isEmpty) throw StateError('Selected floor or section is unavailable.');
      }
      for (final table in tables) {
        final name = (table['name'] as String).trim();
        final prior = await txn.query('dining_tables', where: 'name = ?', whereArgs: [name], limit: 1);
        final id = prior.isEmpty ? _id() : prior.single['id'] as String;
        final payload = <String, Object?>{
          'id': id, 'name': name, 'capacity': table['capacity'],
          'section_id': sectionId ?? 'default-main-floor',
          'shape': table['shape'], 'position_x': table['position_x'],
          'position_y': table['position_y'], 'assigned_server_user_id': null,
          'is_active': true,
        };
        final row = {
          'id': id, 'name': name, 'capacity': table['capacity'], 'is_active': 1,
          'sort_order': 0, 'section_id': sectionId ?? 'default-main-floor',
          'shape': table['shape'], 'position_x': table['position_x'],
          'position_y': table['position_y'], 'assigned_server_user_id': null,
          'operational_status': 'ready',
        };
        if (prior.isEmpty) {
          await txn.insert('dining_tables', row);
        } else {
          await txn.update('dining_tables', row, where: 'id = ?', whereArgs: [id]);
        }
        await _auditAndQueue(txn, actor, action: 'dining_table_created',
          entityType: 'dining_table', entityId: id, payload: payload, key: 'dining-table');
      }
      return tables.length;
    });
  }

  Future<void> assignServer({required AuthSession actor, required String tableId, String? serverUserId}) async {
    final db = await database.database;
    await db.transaction((txn) async {
      await _requireManage(txn, actor);
      final table = await txn.query('dining_tables', where: 'id = ?', whereArgs: [tableId], limit: 1);
      if (table.isEmpty) throw StateError('Dining table not found.');
      if (serverUserId != null) {
        final server = await txn.rawQuery("SELECT u.id FROM users u LEFT JOIN staff_role_overrides r ON r.user_id = u.id WHERE u.id = ? AND u.is_active = 1 AND (u.role = 'server' OR r.role = 'server')", [serverUserId]);
        if (server.isEmpty) throw StateError('Choose an active server account.');
      }
      await txn.update('dining_tables', {'assigned_server_user_id': serverUserId}, where: 'id = ?', whereArgs: [tableId]);
      await _auditAndQueue(txn, actor, action: 'dining_table_server_assigned', entityType: 'dining_table', entityId: tableId, payload: {'id': tableId, 'assigned_server_user_id': serverUserId}, key: 'dining-table-server');
    });
  }

  Future<void> mergeTables({required AuthSession actor, required String primaryTableId, required List<String> tableIds}) async {
    final ids = {...tableIds, primaryTableId};
    if (ids.length < 2) throw ArgumentError('Select at least two tables to merge.');
    final db = await database.database;
    await db.transaction((txn) async {
      await _requireManage(txn, actor);
      final placeholders = List.filled(ids.length, '?').join(',');
      final rows = await txn.rawQuery('SELECT id, is_active FROM dining_tables WHERE id IN ($placeholders)', ids.toList());
      if (rows.length != ids.length || rows.any((r) => r['is_active'] != 1)) throw StateError('All selected tables must exist and be active.');
      final existing = await txn.rawQuery('SELECT DISTINCT merge_group_id FROM dining_tables WHERE id IN ($placeholders) AND merge_group_id IS NOT NULL', ids.toList());
      if (existing.isNotEmpty) throw StateError('Split the existing table group before merging these tables.');
      final notReady = await txn.query('dining_tables', columns: ['id'],
        where: "id IN ($placeholders) AND operational_status != 'ready'", whereArgs: ids.toList(), limit: 1);
      if (notReady.isNotEmpty) throw StateError('Only clean, available tables can be merged.');
      final activeOrders = await txn.query('orders', columns: ['id'],
        where: "table_id IN ($placeholders) AND status NOT IN ('completed','cancelled')",
        whereArgs: ids.toList(), limit: 1);
      if (activeOrders.isNotEmpty) throw StateError('Complete or transfer active orders before merging tables.');
      final reservationIds = ids.toList();
      final reservations = await txn.rawQuery("""
        SELECT id FROM dining_table_reservations
        WHERE status IN ('booked','seated') AND (
          table_id IN ($placeholders) OR EXISTS (
            SELECT 1 FROM json_each(COALESCE(table_ids_json, '[]')) assigned
            WHERE assigned.value IN ($placeholders)
          )
        ) LIMIT 1
      """, [...reservationIds, ...reservationIds]);
      if (reservations.isNotEmpty) throw StateError('Cancel, complete or reassign reservations before merging tables.');
      final groupId = _id(), now = _now();
      await txn.insert('dining_table_groups', {'id': groupId, 'primary_table_id': primaryTableId, 'name': null, 'created_by_user_id': actor.user.id, 'created_at_utc_ms': now, 'updated_at_utc_ms': now});
      await txn.update('dining_tables', {'merge_group_id': groupId}, where: 'id IN ($placeholders)', whereArgs: ids.toList());
      for (final id in ids) { await _auditAndQueue(txn, actor, action: 'dining_table_merged', entityType: 'dining_table', entityId: id, payload: {'id': id, 'merge_group_id': groupId, 'primary_table_id': primaryTableId}, key: 'dining-table-merge'); }
    });
  }

  Future<void> splitTableGroup({required AuthSession actor, required String tableId}) async {
    final db = await database.database;
    await db.transaction((txn) async {
      await _requireManage(txn, actor);
      final rows = await txn.query('dining_tables', columns: ['merge_group_id'], where: 'id = ?', whereArgs: [tableId], limit: 1);
      if (rows.isEmpty) throw StateError('Dining table not found.');
      final groupId = rows.single['merge_group_id'] as String?;
      if (groupId == null) throw StateError('This table is not part of a merged group.');
      final members = await txn.query('dining_tables', columns: ['id'], where: 'merge_group_id = ?', whereArgs: [groupId]);
      await txn.update('dining_tables', {'merge_group_id': null}, where: 'merge_group_id = ?', whereArgs: [groupId]);
      await txn.delete('dining_table_groups', where: 'id = ?', whereArgs: [groupId]);
      for (final member in members) { final id = member['id'] as String; await _auditAndQueue(txn, actor, action: 'dining_table_split', entityType: 'dining_table', entityId: id, payload: {'id': id, 'merge_group_id': null}, key: 'dining-table-split'); }
    });
  }

  /// Soft-deletes a table so other terminals can receive the tombstone.
  /// Active orders, reservations, and merged groups must be resolved first.
  Future<void> deleteTable({required AuthSession actor, required String tableId}) async {
    final db = await database.database;
    await db.transaction((txn) async {
      await _requireManage(txn, actor);
      final rows = await txn.query('dining_tables', where: 'id = ?', whereArgs: [tableId], limit: 1);
      if (rows.isEmpty || rows.single['is_active'] != 1) throw StateError('Dining table not found.');
      final groupId = rows.single['merge_group_id'] as String?;
      if (groupId != null) throw StateError('Split the merged table group before deleting a table.');
      final occupied = await txn.query('orders', columns: ['id'],
        where: "table_id = ? AND status NOT IN ('completed','cancelled')",
        whereArgs: [tableId], limit: 1);
      if (occupied.isNotEmpty) throw StateError('Complete or transfer the active order before deleting this table.');
      final reserved = await txn.rawQuery("""
        SELECT id FROM dining_table_reservations
        WHERE status IN ('booked','seated') AND (
          table_id = ? OR EXISTS (
            SELECT 1 FROM json_each(COALESCE(table_ids_json, '[]')) assigned
            WHERE assigned.value = ?
          )
        ) LIMIT 1
      """, [tableId, tableId]);
      if (reserved.isNotEmpty) throw StateError('Cancel or complete the active reservation before deleting this table.');
      await txn.update('dining_tables', {'is_active': 0}, where: 'id = ?', whereArgs: [tableId]);
      await _auditAndQueue(txn, actor, action: 'dining_table_deleted',
        entityType: 'dining_table', entityId: tableId,
        payload: {'id': tableId, 'is_active': false}, key: 'dining-table-delete');
    });
  }

  Future<void> setTableActive({required AuthSession actor, required String tableId, required bool active}) async {
    final db = await database.database;
    await db.transaction((txn) async {
      await _requireManage(txn, actor);
      final rows = await txn.query('dining_tables', where: 'id = ?', whereArgs: [tableId], limit: 1);
      if (rows.isEmpty) throw StateError('Dining table not found.');
      if (!active) {
        final groupId = rows.single['merge_group_id'] as String?;
        final occupied = await txn.rawQuery("""
          SELECT id FROM orders WHERE status NOT IN ('completed','cancelled')
            AND table_id IN (SELECT id FROM dining_tables WHERE id = ? OR (? IS NOT NULL AND merge_group_id = ?))
          LIMIT 1
        """, [tableId, groupId, groupId]);
        if (occupied.isNotEmpty) throw StateError('Complete or transfer the merged group order before deactivating this table.');
        final reserved = await txn.rawQuery("""
          SELECT id FROM dining_table_reservations
          WHERE status IN ('booked','seated') AND (
            table_id IN (SELECT id FROM dining_tables WHERE id = ? OR (? IS NOT NULL AND merge_group_id = ?))
            OR EXISTS (
              SELECT 1 FROM json_each(COALESCE(table_ids_json, '[]')) assigned
              WHERE assigned.value IN (
                SELECT id FROM dining_tables WHERE id = ? OR (? IS NOT NULL AND merge_group_id = ?)
              )
            )
          ) LIMIT 1
        """, [tableId, groupId, groupId, tableId, groupId, groupId]);
        if (reserved.isNotEmpty) throw StateError('Cancel or complete the merged group reservation before deactivating this table.');
      }
      await txn.update('dining_tables', {'is_active': active ? 1 : 0}, where: 'id = ?', whereArgs: [tableId]);
      await _auditAndQueue(txn, actor, action: active ? 'dining_table_activated' : 'dining_table_deactivated',
        entityType: 'dining_table', entityId: tableId, payload: {'id': tableId, 'is_active': active}, key: 'dining-table');
    });
  }

  Future<void> setOperationalStatus({required AuthSession actor, required String tableId, required String status}) async {
    if (!['ready', 'cleaning', 'blocked'].contains(status)) throw ArgumentError('Invalid table status.');
    final db = await database.database;
    await db.transaction((txn) async {
      await _requireManage(txn, actor);
      final table = await txn.query('dining_tables', where: 'id = ?', whereArgs: [tableId], limit: 1);
      if (table.isEmpty) throw StateError('Dining table not found.');
      if (status != 'ready') {
        final groupId = table.single['merge_group_id'] as String?;
        final occupied = await txn.rawQuery("""
          SELECT id FROM orders WHERE status NOT IN ('completed','cancelled')
            AND table_id IN (SELECT id FROM dining_tables WHERE id = ? OR (? IS NOT NULL AND merge_group_id = ?))
          LIMIT 1
        """, [tableId, groupId, groupId]);
        if (occupied.isNotEmpty) throw StateError('An active order is attached to this table group. Complete or transfer it first.');
        final reserved = await txn.rawQuery("""
          SELECT id FROM dining_table_reservations
          WHERE status IN ('booked','seated') AND (
            table_id IN (SELECT id FROM dining_tables WHERE id = ? OR (? IS NOT NULL AND merge_group_id = ?))
            OR EXISTS (
              SELECT 1 FROM json_each(COALESCE(table_ids_json, '[]')) assigned
              WHERE assigned.value IN (
                SELECT id FROM dining_tables WHERE id = ? OR (? IS NOT NULL AND merge_group_id = ?)
              )
            )
          ) LIMIT 1
        """, [tableId, groupId, groupId, tableId, groupId, groupId]);
        if (reserved.isNotEmpty) throw StateError('A reservation is attached to this table group. Complete or reassign it first.');
      }
      await txn.update('dining_tables', {'operational_status': status}, where: 'id = ?', whereArgs: [tableId]);
      await _auditAndQueue(txn, actor, action: 'dining_table_status_changed',
        entityType: 'dining_table', entityId: tableId, payload: {'id': tableId, 'operational_status': status}, key: 'dining-table-status');
    });
  }

  Future<void> transferActiveOrder({required AuthSession actor, required String fromTableId, required String toTableId}) async {
    if (fromTableId == toTableId) throw ArgumentError('Choose a different destination table.');
    final db = await database.database;
    await db.transaction((txn) async {
      await _requireManage(txn, actor);
      final sourceTable = await txn.query('dining_tables', where: 'id = ?', whereArgs: [fromTableId], limit: 1);
      final destination = await txn.query('dining_tables', where: "id = ? AND is_active = 1 AND operational_status = 'ready'",
        whereArgs: [toTableId], limit: 1);
      if (sourceTable.isEmpty || destination.isEmpty) throw StateError('Source or destination table is unavailable.');
      final sourceGroup = sourceTable.single['merge_group_id'] as String?;
      final destinationGroup = destination.single['merge_group_id'] as String?;
      if (destinationGroup != null) {
        final unavailableMember = await txn.query('dining_tables', columns: ['id'],
          where: "merge_group_id = ? AND (is_active != 1 OR operational_status != 'ready')",
          whereArgs: [destinationGroup], limit: 1);
        if (unavailableMember.isNotEmpty) throw StateError('Every table in the destination group must be active and ready.');
      }
      final sourceOrders = await txn.rawQuery("""
        SELECT o.* FROM orders o WHERE o.status NOT IN ('completed','cancelled')
          AND o.table_id IN (SELECT id FROM dining_tables WHERE id = ? OR (? IS NOT NULL AND merge_group_id = ?))
        LIMIT 2
      """, [fromTableId, sourceGroup, sourceGroup]);
      if (sourceOrders.length != 1) throw StateError(sourceOrders.isEmpty ? 'No active order to transfer.' : 'Multiple active orders found; transfer is blocked for safety.');
      final occupied = await txn.rawQuery("""
        SELECT o.id FROM orders o WHERE o.status NOT IN ('completed','cancelled')
          AND o.table_id IN (SELECT id FROM dining_tables WHERE id = ? OR (? IS NOT NULL AND merge_group_id = ?))
        LIMIT 1
      """, [toTableId, destinationGroup, destinationGroup]);
      if (occupied.isNotEmpty) throw StateError('Destination table group is already occupied.');
      final destinationPrimary = destinationGroup == null ? toTableId :
        (await txn.query('dining_table_groups', columns: ['primary_table_id'], where: 'id = ?', whereArgs: [destinationGroup], limit: 1)).first['primary_table_id'] as String;
      final now = _now(), orderId = sourceOrders.single['id'] as String;
      await txn.update('orders', {'table_id': destinationPrimary, 'updated_at_utc_ms': now}, where: 'id = ?', whereArgs: [orderId]);
      await _auditAndQueue(txn, actor, action: 'dining_order_transferred',
        entityType: 'order', entityId: orderId,
        payload: {'id': orderId, 'from_table_id': fromTableId, 'table_id': destinationPrimary, 'updated_at_utc_ms': now},
        key: 'dining-order-transfer');
    });
  }

  Future<String> createReservation({required AuthSession actor, required String idempotencyKey,
    required String guestName, String? guestPhone, required int partySize,
    required DateTime reservationAt, int durationMinutes = 90, String? tableId,
    List<String>? tableIds, String? notes}) async {
    final guest = guestName.trim();
    if (guest.isEmpty) throw ArgumentError('Guest name is required.');
    if (partySize < 1 || partySize > 50) throw ArgumentError('Party size must be between 1 and 50.');
    if (reservationAt.isBefore(DateTime.now().subtract(const Duration(minutes: 5)))) throw ArgumentError('Reservation time must be in the future.');
    if (durationMinutes < 15 || durationMinutes > 720) throw ArgumentError('Duration must be between 15 and 720 minutes.');
    if (idempotencyKey.trim().isEmpty) throw ArgumentError('Reservation request key is required.');
    final selectedIds = <String>{...?tableIds, if (tableId != null) tableId}.toList();
    final db = await database.database;
    return db.transaction((txn) async {
      await _requireManage(txn, actor);
      final prior = await txn.query('dining_table_reservations', where: 'idempotency_key = ?', whereArgs: [idempotencyKey], limit: 1);
      if (prior.isNotEmpty) return prior.single['id'] as String;
      var primaryTableId = selectedIds.isEmpty ? null : selectedIds.first;
      if (selectedIds.isNotEmpty) {
        final placeholders = List.filled(selectedIds.length, '?').join(',');
        final selected = await txn.rawQuery(
          "SELECT id, capacity FROM dining_tables WHERE id IN ($placeholders) AND is_active = 1 AND operational_status = 'ready'",
          selectedIds);
        if (selected.length != selectedIds.length) throw StateError('One or more selected tables are unavailable.');
        final selectedPlaceholders = List.filled(selectedIds.length, '?').join(',');
        final occupied = await txn.rawQuery('''
          SELECT id FROM orders
          WHERE status NOT IN ('completed', 'cancelled')
            AND table_id IN (
              SELECT id FROM dining_tables
              WHERE id IN ($selectedPlaceholders)
                OR merge_group_id IN (
                  SELECT merge_group_id FROM dining_tables
                  WHERE id IN ($selectedPlaceholders) AND merge_group_id IS NOT NULL
                )
            )
          LIMIT 1
        ''', [...selectedIds, ...selectedIds]);
        if (occupied.isNotEmpty) {
          throw StateError('One or more selected tables already have an active order.');
        }
        final capacity = selected.fold<int>(0, (sum, row) => sum + (row['capacity'] as int));
        if (capacity < partySize) throw StateError('Selected tables seat $capacity guests, but this reservation needs $partySize. Select another table.');
        final start = reservationAt.toUtc().millisecondsSinceEpoch;
        final end = start + durationMinutes * 60000;
        final overlapping = await txn.query('dining_table_reservations',
          columns: ['id', 'table_id', 'table_ids_json'],
          where: "status IN ('booked', 'seated') AND reservation_at_utc_ms < ? AND reservation_at_utc_ms + duration_minutes * 60000 > ?",
          whereArgs: [end, start]);
        for (final reservation in overlapping) {
          final assigned = <String>{
            if (reservation['table_id'] != null) reservation['table_id'] as String,
            ...((jsonDecode(reservation['table_ids_json'] as String? ?? '[]') as List).whereType<String>()),
          };
          if (assigned.intersection(selectedIds.toSet()).isNotEmpty) {
            throw StateError('One of the selected tables already has a reservation at that time.');
          }
        }
      }
      final id = _id(), now = _now(), at = reservationAt.toUtc().millisecondsSinceEpoch;
      final tableIdsJson = jsonEncode(selectedIds);
      final payload = {'id': id, 'guest_name': guest, 'guest_phone': guestPhone?.trim(),
        'party_size': partySize, 'reservation_at_utc_ms': at, 'duration_minutes': durationMinutes,
        'status': 'booked', 'table_id': primaryTableId, 'table_ids_json': tableIdsJson,
        'notes': notes?.trim(), 'idempotency_key': idempotencyKey};
      await txn.insert('dining_table_reservations', {
        ...payload, 'created_by_user_id': actor.user.id, 'created_at_utc_ms': now, 'updated_at_utc_ms': now,
      });
      await _auditAndQueue(txn, actor, action: 'table_reservation_created',
        entityType: 'dining_table_reservation', entityId: id, payload: payload, key: 'table-reservation');
      return id;
    });
  }

  Future<List<Map<String, Object?>>> getReservations({required AuthSession actor, DateTime? from, DateTime? to}) async {
    final db = await database.database;
    await db.transaction((txn) async {
      await _requireActive(txn, actor);
      if (!actor.can(PosPermission.viewTables)) {
        throw const AuthException('You do not have permission to view reservations.');
      }
    });
    final start = (from ?? DateTime.now()).toUtc().millisecondsSinceEpoch;
    final end = (to ?? DateTime.now().add(const Duration(days: 7))).toUtc().millisecondsSinceEpoch;
    final rows = await db.query('dining_table_reservations',
      where: 'reservation_at_utc_ms BETWEEN ? AND ?', whereArgs: [start, end],
      orderBy: 'reservation_at_utc_ms');
    final result = <Map<String, Object?>>[];
    for (final row in rows) {
      final ids = <String>{
        if (row['table_id'] != null) row['table_id'] as String,
        ...((jsonDecode(row['table_ids_json'] as String? ?? '[]') as List).whereType<String>()),
      }.toList();
      var names = <String>[];
      if (ids.isNotEmpty) {
        final placeholders = List.filled(ids.length, '?').join(',');
        final assigned = await db.rawQuery(
          'SELECT name FROM dining_tables WHERE id IN ($placeholders) ORDER BY name', ids);
        names = assigned.map((item) => item['name'] as String).toList();
      }
      result.add({...row, 'table_ids': ids, 'table_names': names, 'table_name': names.join(', ')});
    }
    return result;
  }

  Future<void> updateReservationStatus({required AuthSession actor, required String reservationId, required String status}) async {
    if (!['seated', 'completed', 'cancelled', 'no_show'].contains(status)) throw ArgumentError('Invalid reservation status.');
    final db = await database.database;
    await db.transaction((txn) async {
      await _requireManage(txn, actor);
      final allowedCurrentStatuses = status == 'seated'
          ? ['booked'] : (status == 'completed' ? ['seated'] : ['booked']);
      final rows = await txn.query('dining_table_reservations',
        where: "id = ? AND status IN (${List.filled(allowedCurrentStatuses.length, '?').join(',')})",
        whereArgs: [reservationId, ...allowedCurrentStatuses], limit: 1);
      if (rows.isEmpty) throw StateError('Reservation cannot transition to $status from its current status.');
      final now = _now();
      await txn.update('dining_table_reservations', {'status': status, 'updated_at_utc_ms': now},
        where: 'id = ?', whereArgs: [reservationId]);
      await _auditAndQueue(txn, actor, action: 'table_reservation_$status',
        entityType: 'dining_table_reservation', entityId: reservationId,
        payload: {'id': reservationId, 'status': status, 'updated_at_utc_ms': now}, key: 'table-reservation-status');
    });
  }

  Future<List<Map<String, Object?>>> getAvailableTables({required AuthSession actor}) async {
    final db = await database.database;
    return db.transaction((txn) async {
      await _requireActive(txn, actor);
      if (!actor.can(PosPermission.viewTables)) {
        throw const AuthException('You do not have permission to view available tables.');
      }
      final now = _now();
      final walkInWindowEnd = now + 90 * 60 * 1000;
      return txn.rawQuery("""
      SELECT t.id, t.name, t.capacity FROM dining_tables t
      WHERE t.is_active = 1 AND t.operational_status = 'ready'
        AND NOT EXISTS (
          SELECT 1 FROM orders o WHERE o.status NOT IN ('completed','cancelled')
            AND o.table_id IN (SELECT member.id FROM dining_tables selected
              JOIN dining_tables member ON member.id = selected.id
                OR (selected.merge_group_id IS NOT NULL AND member.merge_group_id = selected.merge_group_id)
              WHERE selected.id = t.id)
        )
        AND NOT EXISTS (
          SELECT 1 FROM dining_table_reservations r
          WHERE (r.status = 'seated'
            OR (r.status = 'booked'
              AND r.reservation_at_utc_ms < ?
              AND r.reservation_at_utc_ms + r.duration_minutes * 60000 > ?))
            AND (
              r.table_id IN (SELECT member.id FROM dining_tables selected
                JOIN dining_tables member ON member.id = selected.id
                  OR (selected.merge_group_id IS NOT NULL AND member.merge_group_id = selected.merge_group_id)
                WHERE selected.id = t.id)
              OR EXISTS (
                SELECT 1 FROM json_each(COALESCE(r.table_ids_json, '[]')) assigned
                WHERE assigned.value IN (SELECT member.id FROM dining_tables selected
                  JOIN dining_tables member ON member.id = selected.id
                    OR (selected.merge_group_id IS NOT NULL AND member.merge_group_id = selected.merge_group_id)
                  WHERE selected.id = t.id)
              )
            )
        )
      ORDER BY t.sort_order, t.name
    """, [walkInWindowEnd, now]);
    });
  }
}
, caseSensitive: false).hasMatch(row['name'] as String)).toList();
    standardRows.sort((a, b) {
      final aNumber = int.parse(RegExp(r'[0-9]+({required AuthSession actor}) async {
    final db = await database.database;
    return db.transaction((txn) async {
      await _requireViewTables(txn, actor);
      return txn.rawQuery("SELECT u.id, u.display_name FROM users u LEFT JOIN staff_role_overrides r ON r.user_id = u.id WHERE u.is_active = 1 AND (u.role = 'server' OR r.role = 'server') ORDER BY u.display_name COLLATE NOCASE");
    });
  }

  Future<List<Map<String, Object?>>> getSections({required AuthSession actor}) async {
    final db = await database.database;
    return db.transaction((txn) async {
      await _requireViewTables(txn, actor);
      return txn.query('dining_table_sections', where: 'is_active = 1', orderBy: 'sort_order, name');
    });
  }

  Future<String> saveSection({required AuthSession actor, String? id, required String name}) async {
    final clean = name.trim();
    if (clean.isEmpty) throw ArgumentError('Enter a floor or section name.');
    final db = await database.database;
    return db.transaction((txn) async {
      await _requireManage(txn, actor);
      final sectionId = id ?? _id(), now = _now();
      await txn.insert('dining_table_sections', {
        'id': sectionId, 'name': clean, 'sort_order': 0, 'is_active': 1,
        'created_at_utc_ms': now, 'updated_at_utc_ms': now,
      }, conflictAlgorithm: id == null ? ConflictAlgorithm.abort : ConflictAlgorithm.replace);
      await _auditAndQueue(txn, actor, action: 'dining_section_saved',
        entityType: 'dining_table_section', entityId: sectionId,
        payload: {'id': sectionId, 'name': clean, 'is_active': true}, key: 'dining-section');
      return sectionId;
    });
  }

  Future<List<Map<String, Object?>>> getTables({required AuthSession actor, String? sectionId}) async {
    final db = await database.database;
    return db.transaction((txn) async {
      await _requireViewTables(txn, actor);
      final rows = await txn.rawQuery('''
      SELECT t.id, t.name, t.capacity, t.is_active, t.sort_order,
        t.section_id, s.name AS section_name, t.operational_status, t.shape,
        t.position_x, t.position_y, t.assigned_server_user_id, server.display_name AS assigned_server_name, t.merge_group_id,
        o.id AS active_order_id, o.order_number AS active_order_number,
        o.total_paise AS active_order_total, o.payment_status,
        r.id AS reservation_id, r.guest_name AS reserved_guest,
        r.party_size AS reserved_party_size, r.reservation_at_utc_ms, r.status AS reservation_status
      FROM dining_tables t
      LEFT JOIN dining_table_sections s ON s.id = t.section_id
      LEFT JOIN users server ON server.id = t.assigned_server_user_id
      LEFT JOIN orders o ON
        (o.table_id = t.id OR (t.merge_group_id IS NOT NULL AND o.table_id IN
          (SELECT member.id FROM dining_tables member WHERE member.merge_group_id = t.merge_group_id)))
        AND o.status NOT IN ('completed', 'cancelled')
      LEFT JOIN dining_table_reservations r ON
        (r.table_id = t.id OR EXISTS (
          SELECT 1 FROM json_each(COALESCE(r.table_ids_json, '[]')) assigned
          WHERE assigned.value = t.id
        ))
        AND (r.status = 'seated' OR
          (r.status = 'booked' AND r.reservation_at_utc_ms BETWEEN ? AND ?))
      WHERE t.is_active = 1 AND (? IS NULL OR t.section_id = ?)
      GROUP BY t.id
      ORDER BY s.sort_order, t.sort_order, t.name
    ''', [_now() - 30 * 60 * 1000, _now() + 3 * 60 * 60 * 1000, sectionId, sectionId]);
      if (actor.can(PosPermission.viewBillAmounts)) return rows;
      return rows.map((row) {
        final safe = Map<String, Object?>.from(row);
        safe.remove('active_order_total');
        safe.remove('payment_status');
        return safe;
      }).toList();
    });
  }

  Future<String> saveTable({required AuthSession actor, String? id,
    required String name, required int capacity, String? sectionId,
    String shape = 'rectangle', double positionX = 0, double positionY = 0, String? assignedServerUserId}) async {
    final cleanName = name.trim();
    if (cleanName.isEmpty) throw ArgumentError('Enter a table name.');
    if (capacity < 1 || capacity > 50) throw ArgumentError('Capacity must be between 1 and 50.');
    if (!['rectangle', 'round', 'square'].contains(shape)) throw ArgumentError('Invalid table shape.');
    if (!positionX.isFinite || !positionY.isFinite || positionX < 0 || positionX > 1 || positionY < 0 || positionY > 1) {
      throw ArgumentError('Floor-plan positions must be between 0 and 1.');
    }
    final db = await database.database;
    return db.transaction((txn) async {
      await _requireManage(txn, actor);
      if (sectionId != null) {
        final section = await txn.query('dining_table_sections', columns: ['id'],
          where: 'id = ? AND is_active = 1', whereArgs: [sectionId], limit: 1);
        if (section.isEmpty) throw StateError('Selected floor or section is unavailable.');
      }
      // Names are globally unique, including soft-deleted rows. Reuse the
      // existing row/ID when a deleted table name is created again.
      final namedRows = id == null
          ? await txn.query('dining_tables', where: 'name = ?', whereArgs: [cleanName], limit: 1)
          : <Map<String, Object?>>[];
      final tableId = id ?? (namedRows.isNotEmpty ? namedRows.single['id'] as String : _id());
      final existing = await txn.query('dining_tables', where: 'id = ?', whereArgs: [tableId], limit: 1);
      final payload = <String, Object?>{
        'id': tableId, 'name': cleanName, 'capacity': capacity,
        'section_id': sectionId ?? 'default-main-floor', 'shape': shape,
        'position_x': positionX, 'position_y': positionY, 'assigned_server_user_id': assignedServerUserId, 'is_active': true,
      };
      if (existing.isEmpty) {
        await txn.insert('dining_tables', {
          'id': tableId, 'name': cleanName, 'capacity': capacity, 'is_active': 1,
          'sort_order': 0, 'section_id': sectionId ?? 'default-main-floor',
          'shape': shape, 'position_x': positionX, 'position_y': positionY,
          'assigned_server_user_id': assignedServerUserId, 'operational_status': 'ready',
        });
      } else {
        await txn.update('dining_tables', {
          'name': cleanName, 'capacity': capacity, 'section_id': sectionId,
          'shape': shape, 'position_x': positionX, 'position_y': positionY,
          'assigned_server_user_id': assignedServerUserId,
          'is_active': 1,
          'operational_status': 'ready',
        }, where: 'id = ?', whereArgs: [tableId]);
      }
      await _auditAndQueue(txn, actor,
        action: existing.isEmpty ? 'dining_table_created' : 'dining_table_updated',
        entityType: 'dining_table', entityId: tableId, payload: payload, key: 'dining-table');
      return tableId;
    });
  }

  Future<int> createTablesBulk({required AuthSession actor, required List<Map<String, Object?>> tables}) async {
    if (tables.isEmpty) throw ArgumentError('Configure at least one table.');
    final db = await database.database;
    return db.transaction((txn) async {
      await _requireManage(txn, actor);
      final names = <String>{};
      for (final table in tables) {
        final name = (table['name'] as String).trim();
        final capacity = table['capacity'] as int;
        final shape = table['shape'] as String;
        final x = table['position_x'] as double, y = table['position_y'] as double;
        if (name.isEmpty || !names.add(name.toLowerCase())) throw ArgumentError('Table names must be non-empty and unique.');
        if (capacity < 1 || capacity > 50) throw ArgumentError('Capacity must be between 1 and 50.');
        if (!['rectangle', 'round', 'square'].contains(shape)) throw ArgumentError('Invalid table shape.');
        if (!x.isFinite || !y.isFinite || x < 0 || x > 1 || y < 0 || y > 1) throw ArgumentError('Floor-plan positions must be between 0 and 1.');
      }
      final existing = await txn.query('dining_tables', columns: ['name'], where: 'is_active = 1');
      final existingNames = existing.map((row) => (row['name'] as String).toLowerCase()).toSet();
      final duplicates = names.intersection(existingNames);
      if (duplicates.isNotEmpty) throw StateError('Table name already exists: ${duplicates.first}. Choose a different prefix or starting number.');
      final sectionId = tables.first['section_id'] as String?;
      if (tables.any((t) => t['section_id'] != sectionId)) throw ArgumentError('Bulk-created tables must belong to one floor or section.');
      if (sectionId != null && sectionId != 'default-main-floor') {
        final section = await txn.query('dining_table_sections', columns: ['id'], where: 'id = ? AND is_active = 1', whereArgs: [sectionId], limit: 1);
        if (section.isEmpty) throw StateError('Selected floor or section is unavailable.');
      }
      for (final table in tables) {
        final name = (table['name'] as String).trim();
        final prior = await txn.query('dining_tables', where: 'name = ?', whereArgs: [name], limit: 1);
        final id = prior.isEmpty ? _id() : prior.single['id'] as String;
        final payload = <String, Object?>{
          'id': id, 'name': name, 'capacity': table['capacity'],
          'section_id': sectionId ?? 'default-main-floor',
          'shape': table['shape'], 'position_x': table['position_x'],
          'position_y': table['position_y'], 'assigned_server_user_id': null,
          'is_active': true,
        };
        final row = {
          'id': id, 'name': name, 'capacity': table['capacity'], 'is_active': 1,
          'sort_order': 0, 'section_id': sectionId ?? 'default-main-floor',
          'shape': table['shape'], 'position_x': table['position_x'],
          'position_y': table['position_y'], 'assigned_server_user_id': null,
          'operational_status': 'ready',
        };
        if (prior.isEmpty) {
          await txn.insert('dining_tables', row);
        } else {
          await txn.update('dining_tables', row, where: 'id = ?', whereArgs: [id]);
        }
        await _auditAndQueue(txn, actor, action: 'dining_table_created',
          entityType: 'dining_table', entityId: id, payload: payload, key: 'dining-table');
      }
      return tables.length;
    });
  }

  Future<void> assignServer({required AuthSession actor, required String tableId, String? serverUserId}) async {
    final db = await database.database;
    await db.transaction((txn) async {
      await _requireManage(txn, actor);
      final table = await txn.query('dining_tables', where: 'id = ?', whereArgs: [tableId], limit: 1);
      if (table.isEmpty) throw StateError('Dining table not found.');
      if (serverUserId != null) {
        final server = await txn.rawQuery("SELECT u.id FROM users u LEFT JOIN staff_role_overrides r ON r.user_id = u.id WHERE u.id = ? AND u.is_active = 1 AND (u.role = 'server' OR r.role = 'server')", [serverUserId]);
        if (server.isEmpty) throw StateError('Choose an active server account.');
      }
      await txn.update('dining_tables', {'assigned_server_user_id': serverUserId}, where: 'id = ?', whereArgs: [tableId]);
      await _auditAndQueue(txn, actor, action: 'dining_table_server_assigned', entityType: 'dining_table', entityId: tableId, payload: {'id': tableId, 'assigned_server_user_id': serverUserId}, key: 'dining-table-server');
    });
  }

  Future<void> mergeTables({required AuthSession actor, required String primaryTableId, required List<String> tableIds}) async {
    final ids = {...tableIds, primaryTableId};
    if (ids.length < 2) throw ArgumentError('Select at least two tables to merge.');
    final db = await database.database;
    await db.transaction((txn) async {
      await _requireManage(txn, actor);
      final placeholders = List.filled(ids.length, '?').join(',');
      final rows = await txn.rawQuery('SELECT id, is_active FROM dining_tables WHERE id IN ($placeholders)', ids.toList());
      if (rows.length != ids.length || rows.any((r) => r['is_active'] != 1)) throw StateError('All selected tables must exist and be active.');
      final existing = await txn.rawQuery('SELECT DISTINCT merge_group_id FROM dining_tables WHERE id IN ($placeholders) AND merge_group_id IS NOT NULL', ids.toList());
      if (existing.isNotEmpty) throw StateError('Split the existing table group before merging these tables.');
      final notReady = await txn.query('dining_tables', columns: ['id'],
        where: "id IN ($placeholders) AND operational_status != 'ready'", whereArgs: ids.toList(), limit: 1);
      if (notReady.isNotEmpty) throw StateError('Only clean, available tables can be merged.');
      final activeOrders = await txn.query('orders', columns: ['id'],
        where: "table_id IN ($placeholders) AND status NOT IN ('completed','cancelled')",
        whereArgs: ids.toList(), limit: 1);
      if (activeOrders.isNotEmpty) throw StateError('Complete or transfer active orders before merging tables.');
      final reservationIds = ids.toList();
      final reservations = await txn.rawQuery("""
        SELECT id FROM dining_table_reservations
        WHERE status IN ('booked','seated') AND (
          table_id IN ($placeholders) OR EXISTS (
            SELECT 1 FROM json_each(COALESCE(table_ids_json, '[]')) assigned
            WHERE assigned.value IN ($placeholders)
          )
        ) LIMIT 1
      """, [...reservationIds, ...reservationIds]);
      if (reservations.isNotEmpty) throw StateError('Cancel, complete or reassign reservations before merging tables.');
      final groupId = _id(), now = _now();
      await txn.insert('dining_table_groups', {'id': groupId, 'primary_table_id': primaryTableId, 'name': null, 'created_by_user_id': actor.user.id, 'created_at_utc_ms': now, 'updated_at_utc_ms': now});
      await txn.update('dining_tables', {'merge_group_id': groupId}, where: 'id IN ($placeholders)', whereArgs: ids.toList());
      for (final id in ids) { await _auditAndQueue(txn, actor, action: 'dining_table_merged', entityType: 'dining_table', entityId: id, payload: {'id': id, 'merge_group_id': groupId, 'primary_table_id': primaryTableId}, key: 'dining-table-merge'); }
    });
  }

  Future<void> splitTableGroup({required AuthSession actor, required String tableId}) async {
    final db = await database.database;
    await db.transaction((txn) async {
      await _requireManage(txn, actor);
      final rows = await txn.query('dining_tables', columns: ['merge_group_id'], where: 'id = ?', whereArgs: [tableId], limit: 1);
      if (rows.isEmpty) throw StateError('Dining table not found.');
      final groupId = rows.single['merge_group_id'] as String?;
      if (groupId == null) throw StateError('This table is not part of a merged group.');
      final members = await txn.query('dining_tables', columns: ['id'], where: 'merge_group_id = ?', whereArgs: [groupId]);
      await txn.update('dining_tables', {'merge_group_id': null}, where: 'merge_group_id = ?', whereArgs: [groupId]);
      await txn.delete('dining_table_groups', where: 'id = ?', whereArgs: [groupId]);
      for (final member in members) { final id = member['id'] as String; await _auditAndQueue(txn, actor, action: 'dining_table_split', entityType: 'dining_table', entityId: id, payload: {'id': id, 'merge_group_id': null}, key: 'dining-table-split'); }
    });
  }

  /// Soft-deletes a table so other terminals can receive the tombstone.
  /// Active orders, reservations, and merged groups must be resolved first.
  Future<void> deleteTable({required AuthSession actor, required String tableId}) async {
    final db = await database.database;
    await db.transaction((txn) async {
      await _requireManage(txn, actor);
      final rows = await txn.query('dining_tables', where: 'id = ?', whereArgs: [tableId], limit: 1);
      if (rows.isEmpty || rows.single['is_active'] != 1) throw StateError('Dining table not found.');
      final groupId = rows.single['merge_group_id'] as String?;
      if (groupId != null) throw StateError('Split the merged table group before deleting a table.');
      final occupied = await txn.query('orders', columns: ['id'],
        where: "table_id = ? AND status NOT IN ('completed','cancelled')",
        whereArgs: [tableId], limit: 1);
      if (occupied.isNotEmpty) throw StateError('Complete or transfer the active order before deleting this table.');
      final reserved = await txn.rawQuery("""
        SELECT id FROM dining_table_reservations
        WHERE status IN ('booked','seated') AND (
          table_id = ? OR EXISTS (
            SELECT 1 FROM json_each(COALESCE(table_ids_json, '[]')) assigned
            WHERE assigned.value = ?
          )
        ) LIMIT 1
      """, [tableId, tableId]);
      if (reserved.isNotEmpty) throw StateError('Cancel or complete the active reservation before deleting this table.');
      await txn.update('dining_tables', {'is_active': 0}, where: 'id = ?', whereArgs: [tableId]);
      await _auditAndQueue(txn, actor, action: 'dining_table_deleted',
        entityType: 'dining_table', entityId: tableId,
        payload: {'id': tableId, 'is_active': false}, key: 'dining-table-delete');
    });
  }

  Future<void> setTableActive({required AuthSession actor, required String tableId, required bool active}) async {
    final db = await database.database;
    await db.transaction((txn) async {
      await _requireManage(txn, actor);
      final rows = await txn.query('dining_tables', where: 'id = ?', whereArgs: [tableId], limit: 1);
      if (rows.isEmpty) throw StateError('Dining table not found.');
      if (!active) {
        final groupId = rows.single['merge_group_id'] as String?;
        final occupied = await txn.rawQuery("""
          SELECT id FROM orders WHERE status NOT IN ('completed','cancelled')
            AND table_id IN (SELECT id FROM dining_tables WHERE id = ? OR (? IS NOT NULL AND merge_group_id = ?))
          LIMIT 1
        """, [tableId, groupId, groupId]);
        if (occupied.isNotEmpty) throw StateError('Complete or transfer the merged group order before deactivating this table.');
        final reserved = await txn.rawQuery("""
          SELECT id FROM dining_table_reservations
          WHERE status IN ('booked','seated') AND (
            table_id IN (SELECT id FROM dining_tables WHERE id = ? OR (? IS NOT NULL AND merge_group_id = ?))
            OR EXISTS (
              SELECT 1 FROM json_each(COALESCE(table_ids_json, '[]')) assigned
              WHERE assigned.value IN (
                SELECT id FROM dining_tables WHERE id = ? OR (? IS NOT NULL AND merge_group_id = ?)
              )
            )
          ) LIMIT 1
        """, [tableId, groupId, groupId, tableId, groupId, groupId]);
        if (reserved.isNotEmpty) throw StateError('Cancel or complete the merged group reservation before deactivating this table.');
      }
      await txn.update('dining_tables', {'is_active': active ? 1 : 0}, where: 'id = ?', whereArgs: [tableId]);
      await _auditAndQueue(txn, actor, action: active ? 'dining_table_activated' : 'dining_table_deactivated',
        entityType: 'dining_table', entityId: tableId, payload: {'id': tableId, 'is_active': active}, key: 'dining-table');
    });
  }

  Future<void> setOperationalStatus({required AuthSession actor, required String tableId, required String status}) async {
    if (!['ready', 'cleaning', 'blocked'].contains(status)) throw ArgumentError('Invalid table status.');
    final db = await database.database;
    await db.transaction((txn) async {
      await _requireManage(txn, actor);
      final table = await txn.query('dining_tables', where: 'id = ?', whereArgs: [tableId], limit: 1);
      if (table.isEmpty) throw StateError('Dining table not found.');
      if (status != 'ready') {
        final groupId = table.single['merge_group_id'] as String?;
        final occupied = await txn.rawQuery("""
          SELECT id FROM orders WHERE status NOT IN ('completed','cancelled')
            AND table_id IN (SELECT id FROM dining_tables WHERE id = ? OR (? IS NOT NULL AND merge_group_id = ?))
          LIMIT 1
        """, [tableId, groupId, groupId]);
        if (occupied.isNotEmpty) throw StateError('An active order is attached to this table group. Complete or transfer it first.');
        final reserved = await txn.rawQuery("""
          SELECT id FROM dining_table_reservations
          WHERE status IN ('booked','seated') AND (
            table_id IN (SELECT id FROM dining_tables WHERE id = ? OR (? IS NOT NULL AND merge_group_id = ?))
            OR EXISTS (
              SELECT 1 FROM json_each(COALESCE(table_ids_json, '[]')) assigned
              WHERE assigned.value IN (
                SELECT id FROM dining_tables WHERE id = ? OR (? IS NOT NULL AND merge_group_id = ?)
              )
            )
          ) LIMIT 1
        """, [tableId, groupId, groupId, tableId, groupId, groupId]);
        if (reserved.isNotEmpty) throw StateError('A reservation is attached to this table group. Complete or reassign it first.');
      }
      await txn.update('dining_tables', {'operational_status': status}, where: 'id = ?', whereArgs: [tableId]);
      await _auditAndQueue(txn, actor, action: 'dining_table_status_changed',
        entityType: 'dining_table', entityId: tableId, payload: {'id': tableId, 'operational_status': status}, key: 'dining-table-status');
    });
  }

  Future<void> transferActiveOrder({required AuthSession actor, required String fromTableId, required String toTableId}) async {
    if (fromTableId == toTableId) throw ArgumentError('Choose a different destination table.');
    final db = await database.database;
    await db.transaction((txn) async {
      await _requireManage(txn, actor);
      final sourceTable = await txn.query('dining_tables', where: 'id = ?', whereArgs: [fromTableId], limit: 1);
      final destination = await txn.query('dining_tables', where: "id = ? AND is_active = 1 AND operational_status = 'ready'",
        whereArgs: [toTableId], limit: 1);
      if (sourceTable.isEmpty || destination.isEmpty) throw StateError('Source or destination table is unavailable.');
      final sourceGroup = sourceTable.single['merge_group_id'] as String?;
      final destinationGroup = destination.single['merge_group_id'] as String?;
      if (destinationGroup != null) {
        final unavailableMember = await txn.query('dining_tables', columns: ['id'],
          where: "merge_group_id = ? AND (is_active != 1 OR operational_status != 'ready')",
          whereArgs: [destinationGroup], limit: 1);
        if (unavailableMember.isNotEmpty) throw StateError('Every table in the destination group must be active and ready.');
      }
      final sourceOrders = await txn.rawQuery("""
        SELECT o.* FROM orders o WHERE o.status NOT IN ('completed','cancelled')
          AND o.table_id IN (SELECT id FROM dining_tables WHERE id = ? OR (? IS NOT NULL AND merge_group_id = ?))
        LIMIT 2
      """, [fromTableId, sourceGroup, sourceGroup]);
      if (sourceOrders.length != 1) throw StateError(sourceOrders.isEmpty ? 'No active order to transfer.' : 'Multiple active orders found; transfer is blocked for safety.');
      final occupied = await txn.rawQuery("""
        SELECT o.id FROM orders o WHERE o.status NOT IN ('completed','cancelled')
          AND o.table_id IN (SELECT id FROM dining_tables WHERE id = ? OR (? IS NOT NULL AND merge_group_id = ?))
        LIMIT 1
      """, [toTableId, destinationGroup, destinationGroup]);
      if (occupied.isNotEmpty) throw StateError('Destination table group is already occupied.');
      final destinationPrimary = destinationGroup == null ? toTableId :
        (await txn.query('dining_table_groups', columns: ['primary_table_id'], where: 'id = ?', whereArgs: [destinationGroup], limit: 1)).first['primary_table_id'] as String;
      final now = _now(), orderId = sourceOrders.single['id'] as String;
      await txn.update('orders', {'table_id': destinationPrimary, 'updated_at_utc_ms': now}, where: 'id = ?', whereArgs: [orderId]);
      await _auditAndQueue(txn, actor, action: 'dining_order_transferred',
        entityType: 'order', entityId: orderId,
        payload: {'id': orderId, 'from_table_id': fromTableId, 'table_id': destinationPrimary, 'updated_at_utc_ms': now},
        key: 'dining-order-transfer');
    });
  }

  Future<String> createReservation({required AuthSession actor, required String idempotencyKey,
    required String guestName, String? guestPhone, required int partySize,
    required DateTime reservationAt, int durationMinutes = 90, String? tableId,
    List<String>? tableIds, String? notes}) async {
    final guest = guestName.trim();
    if (guest.isEmpty) throw ArgumentError('Guest name is required.');
    if (partySize < 1 || partySize > 50) throw ArgumentError('Party size must be between 1 and 50.');
    if (reservationAt.isBefore(DateTime.now().subtract(const Duration(minutes: 5)))) throw ArgumentError('Reservation time must be in the future.');
    if (durationMinutes < 15 || durationMinutes > 720) throw ArgumentError('Duration must be between 15 and 720 minutes.');
    if (idempotencyKey.trim().isEmpty) throw ArgumentError('Reservation request key is required.');
    final selectedIds = <String>{...?tableIds, if (tableId != null) tableId}.toList();
    final db = await database.database;
    return db.transaction((txn) async {
      await _requireManage(txn, actor);
      final prior = await txn.query('dining_table_reservations', where: 'idempotency_key = ?', whereArgs: [idempotencyKey], limit: 1);
      if (prior.isNotEmpty) return prior.single['id'] as String;
      var primaryTableId = selectedIds.isEmpty ? null : selectedIds.first;
      if (selectedIds.isNotEmpty) {
        final placeholders = List.filled(selectedIds.length, '?').join(',');
        final selected = await txn.rawQuery(
          "SELECT id, capacity FROM dining_tables WHERE id IN ($placeholders) AND is_active = 1 AND operational_status = 'ready'",
          selectedIds);
        if (selected.length != selectedIds.length) throw StateError('One or more selected tables are unavailable.');
        final selectedPlaceholders = List.filled(selectedIds.length, '?').join(',');
        final occupied = await txn.rawQuery('''
          SELECT id FROM orders
          WHERE status NOT IN ('completed', 'cancelled')
            AND table_id IN (
              SELECT id FROM dining_tables
              WHERE id IN ($selectedPlaceholders)
                OR merge_group_id IN (
                  SELECT merge_group_id FROM dining_tables
                  WHERE id IN ($selectedPlaceholders) AND merge_group_id IS NOT NULL
                )
            )
          LIMIT 1
        ''', [...selectedIds, ...selectedIds]);
        if (occupied.isNotEmpty) {
          throw StateError('One or more selected tables already have an active order.');
        }
        final capacity = selected.fold<int>(0, (sum, row) => sum + (row['capacity'] as int));
        if (capacity < partySize) throw StateError('Selected tables seat $capacity guests, but this reservation needs $partySize. Select another table.');
        final start = reservationAt.toUtc().millisecondsSinceEpoch;
        final end = start + durationMinutes * 60000;
        final overlapping = await txn.query('dining_table_reservations',
          columns: ['id', 'table_id', 'table_ids_json'],
          where: "status IN ('booked', 'seated') AND reservation_at_utc_ms < ? AND reservation_at_utc_ms + duration_minutes * 60000 > ?",
          whereArgs: [end, start]);
        for (final reservation in overlapping) {
          final assigned = <String>{
            if (reservation['table_id'] != null) reservation['table_id'] as String,
            ...((jsonDecode(reservation['table_ids_json'] as String? ?? '[]') as List).whereType<String>()),
          };
          if (assigned.intersection(selectedIds.toSet()).isNotEmpty) {
            throw StateError('One of the selected tables already has a reservation at that time.');
          }
        }
      }
      final id = _id(), now = _now(), at = reservationAt.toUtc().millisecondsSinceEpoch;
      final tableIdsJson = jsonEncode(selectedIds);
      final payload = {'id': id, 'guest_name': guest, 'guest_phone': guestPhone?.trim(),
        'party_size': partySize, 'reservation_at_utc_ms': at, 'duration_minutes': durationMinutes,
        'status': 'booked', 'table_id': primaryTableId, 'table_ids_json': tableIdsJson,
        'notes': notes?.trim(), 'idempotency_key': idempotencyKey};
      await txn.insert('dining_table_reservations', {
        ...payload, 'created_by_user_id': actor.user.id, 'created_at_utc_ms': now, 'updated_at_utc_ms': now,
      });
      await _auditAndQueue(txn, actor, action: 'table_reservation_created',
        entityType: 'dining_table_reservation', entityId: id, payload: payload, key: 'table-reservation');
      return id;
    });
  }

  Future<List<Map<String, Object?>>> getReservations({required AuthSession actor, DateTime? from, DateTime? to}) async {
    final db = await database.database;
    await db.transaction((txn) async {
      await _requireActive(txn, actor);
      if (!actor.can(PosPermission.viewTables)) {
        throw const AuthException('You do not have permission to view reservations.');
      }
    });
    final start = (from ?? DateTime.now()).toUtc().millisecondsSinceEpoch;
    final end = (to ?? DateTime.now().add(const Duration(days: 7))).toUtc().millisecondsSinceEpoch;
    final rows = await db.query('dining_table_reservations',
      where: 'reservation_at_utc_ms BETWEEN ? AND ?', whereArgs: [start, end],
      orderBy: 'reservation_at_utc_ms');
    final result = <Map<String, Object?>>[];
    for (final row in rows) {
      final ids = <String>{
        if (row['table_id'] != null) row['table_id'] as String,
        ...((jsonDecode(row['table_ids_json'] as String? ?? '[]') as List).whereType<String>()),
      }.toList();
      var names = <String>[];
      if (ids.isNotEmpty) {
        final placeholders = List.filled(ids.length, '?').join(',');
        final assigned = await db.rawQuery(
          'SELECT name FROM dining_tables WHERE id IN ($placeholders) ORDER BY name', ids);
        names = assigned.map((item) => item['name'] as String).toList();
      }
      result.add({...row, 'table_ids': ids, 'table_names': names, 'table_name': names.join(', ')});
    }
    return result;
  }

  Future<void> updateReservationStatus({required AuthSession actor, required String reservationId, required String status}) async {
    if (!['seated', 'completed', 'cancelled', 'no_show'].contains(status)) throw ArgumentError('Invalid reservation status.');
    final db = await database.database;
    await db.transaction((txn) async {
      await _requireManage(txn, actor);
      final allowedCurrentStatuses = status == 'seated'
          ? ['booked'] : (status == 'completed' ? ['seated'] : ['booked']);
      final rows = await txn.query('dining_table_reservations',
        where: "id = ? AND status IN (${List.filled(allowedCurrentStatuses.length, '?').join(',')})",
        whereArgs: [reservationId, ...allowedCurrentStatuses], limit: 1);
      if (rows.isEmpty) throw StateError('Reservation cannot transition to $status from its current status.');
      final now = _now();
      await txn.update('dining_table_reservations', {'status': status, 'updated_at_utc_ms': now},
        where: 'id = ?', whereArgs: [reservationId]);
      await _auditAndQueue(txn, actor, action: 'table_reservation_$status',
        entityType: 'dining_table_reservation', entityId: reservationId,
        payload: {'id': reservationId, 'status': status, 'updated_at_utc_ms': now}, key: 'table-reservation-status');
    });
  }

  Future<List<Map<String, Object?>>> getAvailableTables({required AuthSession actor}) async {
    final db = await database.database;
    return db.transaction((txn) async {
      await _requireActive(txn, actor);
      if (!actor.can(PosPermission.viewTables)) {
        throw const AuthException('You do not have permission to view available tables.');
      }
      final now = _now();
      final walkInWindowEnd = now + 90 * 60 * 1000;
      return txn.rawQuery("""
      SELECT t.id, t.name, t.capacity FROM dining_tables t
      WHERE t.is_active = 1 AND t.operational_status = 'ready'
        AND NOT EXISTS (
          SELECT 1 FROM orders o WHERE o.status NOT IN ('completed','cancelled')
            AND o.table_id IN (SELECT member.id FROM dining_tables selected
              JOIN dining_tables member ON member.id = selected.id
                OR (selected.merge_group_id IS NOT NULL AND member.merge_group_id = selected.merge_group_id)
              WHERE selected.id = t.id)
        )
        AND NOT EXISTS (
          SELECT 1 FROM dining_table_reservations r
          WHERE (r.status = 'seated'
            OR (r.status = 'booked'
              AND r.reservation_at_utc_ms < ?
              AND r.reservation_at_utc_ms + r.duration_minutes * 60000 > ?))
            AND (
              r.table_id IN (SELECT member.id FROM dining_tables selected
                JOIN dining_tables member ON member.id = selected.id
                  OR (selected.merge_group_id IS NOT NULL AND member.merge_group_id = selected.merge_group_id)
                WHERE selected.id = t.id)
              OR EXISTS (
                SELECT 1 FROM json_each(COALESCE(r.table_ids_json, '[]')) assigned
                WHERE assigned.value IN (SELECT member.id FROM dining_tables selected
                  JOIN dining_tables member ON member.id = selected.id
                    OR (selected.merge_group_id IS NOT NULL AND member.merge_group_id = selected.merge_group_id)
                  WHERE selected.id = t.id)
              )
            )
        )
      ORDER BY t.sort_order, t.name
    """, [walkInWindowEnd, now]);
    });
  }
}
).firstMatch(a['name'] as String)!.group(0)!);
      final bNumber = int.parse(RegExp(r'[0-9]+({required AuthSession actor}) async {
    final db = await database.database;
    return db.transaction((txn) async {
      await _requireViewTables(txn, actor);
      return txn.rawQuery("SELECT u.id, u.display_name FROM users u LEFT JOIN staff_role_overrides r ON r.user_id = u.id WHERE u.is_active = 1 AND (u.role = 'server' OR r.role = 'server') ORDER BY u.display_name COLLATE NOCASE");
    });
  }

  Future<List<Map<String, Object?>>> getSections({required AuthSession actor}) async {
    final db = await database.database;
    return db.transaction((txn) async {
      await _requireViewTables(txn, actor);
      return txn.query('dining_table_sections', where: 'is_active = 1', orderBy: 'sort_order, name');
    });
  }

  Future<String> saveSection({required AuthSession actor, String? id, required String name}) async {
    final clean = name.trim();
    if (clean.isEmpty) throw ArgumentError('Enter a floor or section name.');
    final db = await database.database;
    return db.transaction((txn) async {
      await _requireManage(txn, actor);
      final sectionId = id ?? _id(), now = _now();
      await txn.insert('dining_table_sections', {
        'id': sectionId, 'name': clean, 'sort_order': 0, 'is_active': 1,
        'created_at_utc_ms': now, 'updated_at_utc_ms': now,
      }, conflictAlgorithm: id == null ? ConflictAlgorithm.abort : ConflictAlgorithm.replace);
      await _auditAndQueue(txn, actor, action: 'dining_section_saved',
        entityType: 'dining_table_section', entityId: sectionId,
        payload: {'id': sectionId, 'name': clean, 'is_active': true}, key: 'dining-section');
      return sectionId;
    });
  }

  Future<List<Map<String, Object?>>> getTables({required AuthSession actor, String? sectionId}) async {
    final db = await database.database;
    return db.transaction((txn) async {
      await _requireViewTables(txn, actor);
      final rows = await txn.rawQuery('''
      SELECT t.id, t.name, t.capacity, t.is_active, t.sort_order,
        t.section_id, s.name AS section_name, t.operational_status, t.shape,
        t.position_x, t.position_y, t.assigned_server_user_id, server.display_name AS assigned_server_name, t.merge_group_id,
        o.id AS active_order_id, o.order_number AS active_order_number,
        o.total_paise AS active_order_total, o.payment_status,
        r.id AS reservation_id, r.guest_name AS reserved_guest,
        r.party_size AS reserved_party_size, r.reservation_at_utc_ms, r.status AS reservation_status
      FROM dining_tables t
      LEFT JOIN dining_table_sections s ON s.id = t.section_id
      LEFT JOIN users server ON server.id = t.assigned_server_user_id
      LEFT JOIN orders o ON
        (o.table_id = t.id OR (t.merge_group_id IS NOT NULL AND o.table_id IN
          (SELECT member.id FROM dining_tables member WHERE member.merge_group_id = t.merge_group_id)))
        AND o.status NOT IN ('completed', 'cancelled')
      LEFT JOIN dining_table_reservations r ON
        (r.table_id = t.id OR EXISTS (
          SELECT 1 FROM json_each(COALESCE(r.table_ids_json, '[]')) assigned
          WHERE assigned.value = t.id
        ))
        AND (r.status = 'seated' OR
          (r.status = 'booked' AND r.reservation_at_utc_ms BETWEEN ? AND ?))
      WHERE t.is_active = 1 AND (? IS NULL OR t.section_id = ?)
      GROUP BY t.id
      ORDER BY s.sort_order, t.sort_order, t.name
    ''', [_now() - 30 * 60 * 1000, _now() + 3 * 60 * 60 * 1000, sectionId, sectionId]);
      if (actor.can(PosPermission.viewBillAmounts)) return rows;
      return rows.map((row) {
        final safe = Map<String, Object?>.from(row);
        safe.remove('active_order_total');
        safe.remove('payment_status');
        return safe;
      }).toList();
    });
  }

  Future<String> saveTable({required AuthSession actor, String? id,
    required String name, required int capacity, String? sectionId,
    String shape = 'rectangle', double positionX = 0, double positionY = 0, String? assignedServerUserId}) async {
    final cleanName = name.trim();
    if (cleanName.isEmpty) throw ArgumentError('Enter a table name.');
    if (capacity < 1 || capacity > 50) throw ArgumentError('Capacity must be between 1 and 50.');
    if (!['rectangle', 'round', 'square'].contains(shape)) throw ArgumentError('Invalid table shape.');
    if (!positionX.isFinite || !positionY.isFinite || positionX < 0 || positionX > 1 || positionY < 0 || positionY > 1) {
      throw ArgumentError('Floor-plan positions must be between 0 and 1.');
    }
    final db = await database.database;
    return db.transaction((txn) async {
      await _requireManage(txn, actor);
      if (sectionId != null) {
        final section = await txn.query('dining_table_sections', columns: ['id'],
          where: 'id = ? AND is_active = 1', whereArgs: [sectionId], limit: 1);
        if (section.isEmpty) throw StateError('Selected floor or section is unavailable.');
      }
      // Names are globally unique, including soft-deleted rows. Reuse the
      // existing row/ID when a deleted table name is created again.
      final namedRows = id == null
          ? await txn.query('dining_tables', where: 'name = ?', whereArgs: [cleanName], limit: 1)
          : <Map<String, Object?>>[];
      final tableId = id ?? (namedRows.isNotEmpty ? namedRows.single['id'] as String : _id());
      final existing = await txn.query('dining_tables', where: 'id = ?', whereArgs: [tableId], limit: 1);
      final payload = <String, Object?>{
        'id': tableId, 'name': cleanName, 'capacity': capacity,
        'section_id': sectionId ?? 'default-main-floor', 'shape': shape,
        'position_x': positionX, 'position_y': positionY, 'assigned_server_user_id': assignedServerUserId, 'is_active': true,
      };
      if (existing.isEmpty) {
        await txn.insert('dining_tables', {
          'id': tableId, 'name': cleanName, 'capacity': capacity, 'is_active': 1,
          'sort_order': 0, 'section_id': sectionId ?? 'default-main-floor',
          'shape': shape, 'position_x': positionX, 'position_y': positionY,
          'assigned_server_user_id': assignedServerUserId, 'operational_status': 'ready',
        });
      } else {
        await txn.update('dining_tables', {
          'name': cleanName, 'capacity': capacity, 'section_id': sectionId,
          'shape': shape, 'position_x': positionX, 'position_y': positionY,
          'assigned_server_user_id': assignedServerUserId,
          'is_active': 1,
          'operational_status': 'ready',
        }, where: 'id = ?', whereArgs: [tableId]);
      }
      await _auditAndQueue(txn, actor,
        action: existing.isEmpty ? 'dining_table_created' : 'dining_table_updated',
        entityType: 'dining_table', entityId: tableId, payload: payload, key: 'dining-table');
      return tableId;
    });
  }

  Future<int> createTablesBulk({required AuthSession actor, required List<Map<String, Object?>> tables}) async {
    if (tables.isEmpty) throw ArgumentError('Configure at least one table.');
    final db = await database.database;
    return db.transaction((txn) async {
      await _requireManage(txn, actor);
      final names = <String>{};
      for (final table in tables) {
        final name = (table['name'] as String).trim();
        final capacity = table['capacity'] as int;
        final shape = table['shape'] as String;
        final x = table['position_x'] as double, y = table['position_y'] as double;
        if (name.isEmpty || !names.add(name.toLowerCase())) throw ArgumentError('Table names must be non-empty and unique.');
        if (capacity < 1 || capacity > 50) throw ArgumentError('Capacity must be between 1 and 50.');
        if (!['rectangle', 'round', 'square'].contains(shape)) throw ArgumentError('Invalid table shape.');
        if (!x.isFinite || !y.isFinite || x < 0 || x > 1 || y < 0 || y > 1) throw ArgumentError('Floor-plan positions must be between 0 and 1.');
      }
      final existing = await txn.query('dining_tables', columns: ['name'], where: 'is_active = 1');
      final existingNames = existing.map((row) => (row['name'] as String).toLowerCase()).toSet();
      final duplicates = names.intersection(existingNames);
      if (duplicates.isNotEmpty) throw StateError('Table name already exists: ${duplicates.first}. Choose a different prefix or starting number.');
      final sectionId = tables.first['section_id'] as String?;
      if (tables.any((t) => t['section_id'] != sectionId)) throw ArgumentError('Bulk-created tables must belong to one floor or section.');
      if (sectionId != null && sectionId != 'default-main-floor') {
        final section = await txn.query('dining_table_sections', columns: ['id'], where: 'id = ? AND is_active = 1', whereArgs: [sectionId], limit: 1);
        if (section.isEmpty) throw StateError('Selected floor or section is unavailable.');
      }
      for (final table in tables) {
        final name = (table['name'] as String).trim();
        final prior = await txn.query('dining_tables', where: 'name = ?', whereArgs: [name], limit: 1);
        final id = prior.isEmpty ? _id() : prior.single['id'] as String;
        final payload = <String, Object?>{
          'id': id, 'name': name, 'capacity': table['capacity'],
          'section_id': sectionId ?? 'default-main-floor',
          'shape': table['shape'], 'position_x': table['position_x'],
          'position_y': table['position_y'], 'assigned_server_user_id': null,
          'is_active': true,
        };
        final row = {
          'id': id, 'name': name, 'capacity': table['capacity'], 'is_active': 1,
          'sort_order': 0, 'section_id': sectionId ?? 'default-main-floor',
          'shape': table['shape'], 'position_x': table['position_x'],
          'position_y': table['position_y'], 'assigned_server_user_id': null,
          'operational_status': 'ready',
        };
        if (prior.isEmpty) {
          await txn.insert('dining_tables', row);
        } else {
          await txn.update('dining_tables', row, where: 'id = ?', whereArgs: [id]);
        }
        await _auditAndQueue(txn, actor, action: 'dining_table_created',
          entityType: 'dining_table', entityId: id, payload: payload, key: 'dining-table');
      }
      return tables.length;
    });
  }

  Future<void> assignServer({required AuthSession actor, required String tableId, String? serverUserId}) async {
    final db = await database.database;
    await db.transaction((txn) async {
      await _requireManage(txn, actor);
      final table = await txn.query('dining_tables', where: 'id = ?', whereArgs: [tableId], limit: 1);
      if (table.isEmpty) throw StateError('Dining table not found.');
      if (serverUserId != null) {
        final server = await txn.rawQuery("SELECT u.id FROM users u LEFT JOIN staff_role_overrides r ON r.user_id = u.id WHERE u.id = ? AND u.is_active = 1 AND (u.role = 'server' OR r.role = 'server')", [serverUserId]);
        if (server.isEmpty) throw StateError('Choose an active server account.');
      }
      await txn.update('dining_tables', {'assigned_server_user_id': serverUserId}, where: 'id = ?', whereArgs: [tableId]);
      await _auditAndQueue(txn, actor, action: 'dining_table_server_assigned', entityType: 'dining_table', entityId: tableId, payload: {'id': tableId, 'assigned_server_user_id': serverUserId}, key: 'dining-table-server');
    });
  }

  Future<void> mergeTables({required AuthSession actor, required String primaryTableId, required List<String> tableIds}) async {
    final ids = {...tableIds, primaryTableId};
    if (ids.length < 2) throw ArgumentError('Select at least two tables to merge.');
    final db = await database.database;
    await db.transaction((txn) async {
      await _requireManage(txn, actor);
      final placeholders = List.filled(ids.length, '?').join(',');
      final rows = await txn.rawQuery('SELECT id, is_active FROM dining_tables WHERE id IN ($placeholders)', ids.toList());
      if (rows.length != ids.length || rows.any((r) => r['is_active'] != 1)) throw StateError('All selected tables must exist and be active.');
      final existing = await txn.rawQuery('SELECT DISTINCT merge_group_id FROM dining_tables WHERE id IN ($placeholders) AND merge_group_id IS NOT NULL', ids.toList());
      if (existing.isNotEmpty) throw StateError('Split the existing table group before merging these tables.');
      final notReady = await txn.query('dining_tables', columns: ['id'],
        where: "id IN ($placeholders) AND operational_status != 'ready'", whereArgs: ids.toList(), limit: 1);
      if (notReady.isNotEmpty) throw StateError('Only clean, available tables can be merged.');
      final activeOrders = await txn.query('orders', columns: ['id'],
        where: "table_id IN ($placeholders) AND status NOT IN ('completed','cancelled')",
        whereArgs: ids.toList(), limit: 1);
      if (activeOrders.isNotEmpty) throw StateError('Complete or transfer active orders before merging tables.');
      final reservationIds = ids.toList();
      final reservations = await txn.rawQuery("""
        SELECT id FROM dining_table_reservations
        WHERE status IN ('booked','seated') AND (
          table_id IN ($placeholders) OR EXISTS (
            SELECT 1 FROM json_each(COALESCE(table_ids_json, '[]')) assigned
            WHERE assigned.value IN ($placeholders)
          )
        ) LIMIT 1
      """, [...reservationIds, ...reservationIds]);
      if (reservations.isNotEmpty) throw StateError('Cancel, complete or reassign reservations before merging tables.');
      final groupId = _id(), now = _now();
      await txn.insert('dining_table_groups', {'id': groupId, 'primary_table_id': primaryTableId, 'name': null, 'created_by_user_id': actor.user.id, 'created_at_utc_ms': now, 'updated_at_utc_ms': now});
      await txn.update('dining_tables', {'merge_group_id': groupId}, where: 'id IN ($placeholders)', whereArgs: ids.toList());
      for (final id in ids) { await _auditAndQueue(txn, actor, action: 'dining_table_merged', entityType: 'dining_table', entityId: id, payload: {'id': id, 'merge_group_id': groupId, 'primary_table_id': primaryTableId}, key: 'dining-table-merge'); }
    });
  }

  Future<void> splitTableGroup({required AuthSession actor, required String tableId}) async {
    final db = await database.database;
    await db.transaction((txn) async {
      await _requireManage(txn, actor);
      final rows = await txn.query('dining_tables', columns: ['merge_group_id'], where: 'id = ?', whereArgs: [tableId], limit: 1);
      if (rows.isEmpty) throw StateError('Dining table not found.');
      final groupId = rows.single['merge_group_id'] as String?;
      if (groupId == null) throw StateError('This table is not part of a merged group.');
      final members = await txn.query('dining_tables', columns: ['id'], where: 'merge_group_id = ?', whereArgs: [groupId]);
      await txn.update('dining_tables', {'merge_group_id': null}, where: 'merge_group_id = ?', whereArgs: [groupId]);
      await txn.delete('dining_table_groups', where: 'id = ?', whereArgs: [groupId]);
      for (final member in members) { final id = member['id'] as String; await _auditAndQueue(txn, actor, action: 'dining_table_split', entityType: 'dining_table', entityId: id, payload: {'id': id, 'merge_group_id': null}, key: 'dining-table-split'); }
    });
  }

  /// Soft-deletes a table so other terminals can receive the tombstone.
  /// Active orders, reservations, and merged groups must be resolved first.
  Future<void> deleteTable({required AuthSession actor, required String tableId}) async {
    final db = await database.database;
    await db.transaction((txn) async {
      await _requireManage(txn, actor);
      final rows = await txn.query('dining_tables', where: 'id = ?', whereArgs: [tableId], limit: 1);
      if (rows.isEmpty || rows.single['is_active'] != 1) throw StateError('Dining table not found.');
      final groupId = rows.single['merge_group_id'] as String?;
      if (groupId != null) throw StateError('Split the merged table group before deleting a table.');
      final occupied = await txn.query('orders', columns: ['id'],
        where: "table_id = ? AND status NOT IN ('completed','cancelled')",
        whereArgs: [tableId], limit: 1);
      if (occupied.isNotEmpty) throw StateError('Complete or transfer the active order before deleting this table.');
      final reserved = await txn.rawQuery("""
        SELECT id FROM dining_table_reservations
        WHERE status IN ('booked','seated') AND (
          table_id = ? OR EXISTS (
            SELECT 1 FROM json_each(COALESCE(table_ids_json, '[]')) assigned
            WHERE assigned.value = ?
          )
        ) LIMIT 1
      """, [tableId, tableId]);
      if (reserved.isNotEmpty) throw StateError('Cancel or complete the active reservation before deleting this table.');
      await txn.update('dining_tables', {'is_active': 0}, where: 'id = ?', whereArgs: [tableId]);
      await _auditAndQueue(txn, actor, action: 'dining_table_deleted',
        entityType: 'dining_table', entityId: tableId,
        payload: {'id': tableId, 'is_active': false}, key: 'dining-table-delete');
    });
  }

  Future<void> setTableActive({required AuthSession actor, required String tableId, required bool active}) async {
    final db = await database.database;
    await db.transaction((txn) async {
      await _requireManage(txn, actor);
      final rows = await txn.query('dining_tables', where: 'id = ?', whereArgs: [tableId], limit: 1);
      if (rows.isEmpty) throw StateError('Dining table not found.');
      if (!active) {
        final groupId = rows.single['merge_group_id'] as String?;
        final occupied = await txn.rawQuery("""
          SELECT id FROM orders WHERE status NOT IN ('completed','cancelled')
            AND table_id IN (SELECT id FROM dining_tables WHERE id = ? OR (? IS NOT NULL AND merge_group_id = ?))
          LIMIT 1
        """, [tableId, groupId, groupId]);
        if (occupied.isNotEmpty) throw StateError('Complete or transfer the merged group order before deactivating this table.');
        final reserved = await txn.rawQuery("""
          SELECT id FROM dining_table_reservations
          WHERE status IN ('booked','seated') AND (
            table_id IN (SELECT id FROM dining_tables WHERE id = ? OR (? IS NOT NULL AND merge_group_id = ?))
            OR EXISTS (
              SELECT 1 FROM json_each(COALESCE(table_ids_json, '[]')) assigned
              WHERE assigned.value IN (
                SELECT id FROM dining_tables WHERE id = ? OR (? IS NOT NULL AND merge_group_id = ?)
              )
            )
          ) LIMIT 1
        """, [tableId, groupId, groupId, tableId, groupId, groupId]);
        if (reserved.isNotEmpty) throw StateError('Cancel or complete the merged group reservation before deactivating this table.');
      }
      await txn.update('dining_tables', {'is_active': active ? 1 : 0}, where: 'id = ?', whereArgs: [tableId]);
      await _auditAndQueue(txn, actor, action: active ? 'dining_table_activated' : 'dining_table_deactivated',
        entityType: 'dining_table', entityId: tableId, payload: {'id': tableId, 'is_active': active}, key: 'dining-table');
    });
  }

  Future<void> setOperationalStatus({required AuthSession actor, required String tableId, required String status}) async {
    if (!['ready', 'cleaning', 'blocked'].contains(status)) throw ArgumentError('Invalid table status.');
    final db = await database.database;
    await db.transaction((txn) async {
      await _requireManage(txn, actor);
      final table = await txn.query('dining_tables', where: 'id = ?', whereArgs: [tableId], limit: 1);
      if (table.isEmpty) throw StateError('Dining table not found.');
      if (status != 'ready') {
        final groupId = table.single['merge_group_id'] as String?;
        final occupied = await txn.rawQuery("""
          SELECT id FROM orders WHERE status NOT IN ('completed','cancelled')
            AND table_id IN (SELECT id FROM dining_tables WHERE id = ? OR (? IS NOT NULL AND merge_group_id = ?))
          LIMIT 1
        """, [tableId, groupId, groupId]);
        if (occupied.isNotEmpty) throw StateError('An active order is attached to this table group. Complete or transfer it first.');
        final reserved = await txn.rawQuery("""
          SELECT id FROM dining_table_reservations
          WHERE status IN ('booked','seated') AND (
            table_id IN (SELECT id FROM dining_tables WHERE id = ? OR (? IS NOT NULL AND merge_group_id = ?))
            OR EXISTS (
              SELECT 1 FROM json_each(COALESCE(table_ids_json, '[]')) assigned
              WHERE assigned.value IN (
                SELECT id FROM dining_tables WHERE id = ? OR (? IS NOT NULL AND merge_group_id = ?)
              )
            )
          ) LIMIT 1
        """, [tableId, groupId, groupId, tableId, groupId, groupId]);
        if (reserved.isNotEmpty) throw StateError('A reservation is attached to this table group. Complete or reassign it first.');
      }
      await txn.update('dining_tables', {'operational_status': status}, where: 'id = ?', whereArgs: [tableId]);
      await _auditAndQueue(txn, actor, action: 'dining_table_status_changed',
        entityType: 'dining_table', entityId: tableId, payload: {'id': tableId, 'operational_status': status}, key: 'dining-table-status');
    });
  }

  Future<void> transferActiveOrder({required AuthSession actor, required String fromTableId, required String toTableId}) async {
    if (fromTableId == toTableId) throw ArgumentError('Choose a different destination table.');
    final db = await database.database;
    await db.transaction((txn) async {
      await _requireManage(txn, actor);
      final sourceTable = await txn.query('dining_tables', where: 'id = ?', whereArgs: [fromTableId], limit: 1);
      final destination = await txn.query('dining_tables', where: "id = ? AND is_active = 1 AND operational_status = 'ready'",
        whereArgs: [toTableId], limit: 1);
      if (sourceTable.isEmpty || destination.isEmpty) throw StateError('Source or destination table is unavailable.');
      final sourceGroup = sourceTable.single['merge_group_id'] as String?;
      final destinationGroup = destination.single['merge_group_id'] as String?;
      if (destinationGroup != null) {
        final unavailableMember = await txn.query('dining_tables', columns: ['id'],
          where: "merge_group_id = ? AND (is_active != 1 OR operational_status != 'ready')",
          whereArgs: [destinationGroup], limit: 1);
        if (unavailableMember.isNotEmpty) throw StateError('Every table in the destination group must be active and ready.');
      }
      final sourceOrders = await txn.rawQuery("""
        SELECT o.* FROM orders o WHERE o.status NOT IN ('completed','cancelled')
          AND o.table_id IN (SELECT id FROM dining_tables WHERE id = ? OR (? IS NOT NULL AND merge_group_id = ?))
        LIMIT 2
      """, [fromTableId, sourceGroup, sourceGroup]);
      if (sourceOrders.length != 1) throw StateError(sourceOrders.isEmpty ? 'No active order to transfer.' : 'Multiple active orders found; transfer is blocked for safety.');
      final occupied = await txn.rawQuery("""
        SELECT o.id FROM orders o WHERE o.status NOT IN ('completed','cancelled')
          AND o.table_id IN (SELECT id FROM dining_tables WHERE id = ? OR (? IS NOT NULL AND merge_group_id = ?))
        LIMIT 1
      """, [toTableId, destinationGroup, destinationGroup]);
      if (occupied.isNotEmpty) throw StateError('Destination table group is already occupied.');
      final destinationPrimary = destinationGroup == null ? toTableId :
        (await txn.query('dining_table_groups', columns: ['primary_table_id'], where: 'id = ?', whereArgs: [destinationGroup], limit: 1)).first['primary_table_id'] as String;
      final now = _now(), orderId = sourceOrders.single['id'] as String;
      await txn.update('orders', {'table_id': destinationPrimary, 'updated_at_utc_ms': now}, where: 'id = ?', whereArgs: [orderId]);
      await _auditAndQueue(txn, actor, action: 'dining_order_transferred',
        entityType: 'order', entityId: orderId,
        payload: {'id': orderId, 'from_table_id': fromTableId, 'table_id': destinationPrimary, 'updated_at_utc_ms': now},
        key: 'dining-order-transfer');
    });
  }

  Future<String> createReservation({required AuthSession actor, required String idempotencyKey,
    required String guestName, String? guestPhone, required int partySize,
    required DateTime reservationAt, int durationMinutes = 90, String? tableId,
    List<String>? tableIds, String? notes}) async {
    final guest = guestName.trim();
    if (guest.isEmpty) throw ArgumentError('Guest name is required.');
    if (partySize < 1 || partySize > 50) throw ArgumentError('Party size must be between 1 and 50.');
    if (reservationAt.isBefore(DateTime.now().subtract(const Duration(minutes: 5)))) throw ArgumentError('Reservation time must be in the future.');
    if (durationMinutes < 15 || durationMinutes > 720) throw ArgumentError('Duration must be between 15 and 720 minutes.');
    if (idempotencyKey.trim().isEmpty) throw ArgumentError('Reservation request key is required.');
    final selectedIds = <String>{...?tableIds, if (tableId != null) tableId}.toList();
    final db = await database.database;
    return db.transaction((txn) async {
      await _requireManage(txn, actor);
      final prior = await txn.query('dining_table_reservations', where: 'idempotency_key = ?', whereArgs: [idempotencyKey], limit: 1);
      if (prior.isNotEmpty) return prior.single['id'] as String;
      var primaryTableId = selectedIds.isEmpty ? null : selectedIds.first;
      if (selectedIds.isNotEmpty) {
        final placeholders = List.filled(selectedIds.length, '?').join(',');
        final selected = await txn.rawQuery(
          "SELECT id, capacity FROM dining_tables WHERE id IN ($placeholders) AND is_active = 1 AND operational_status = 'ready'",
          selectedIds);
        if (selected.length != selectedIds.length) throw StateError('One or more selected tables are unavailable.');
        final selectedPlaceholders = List.filled(selectedIds.length, '?').join(',');
        final occupied = await txn.rawQuery('''
          SELECT id FROM orders
          WHERE status NOT IN ('completed', 'cancelled')
            AND table_id IN (
              SELECT id FROM dining_tables
              WHERE id IN ($selectedPlaceholders)
                OR merge_group_id IN (
                  SELECT merge_group_id FROM dining_tables
                  WHERE id IN ($selectedPlaceholders) AND merge_group_id IS NOT NULL
                )
            )
          LIMIT 1
        ''', [...selectedIds, ...selectedIds]);
        if (occupied.isNotEmpty) {
          throw StateError('One or more selected tables already have an active order.');
        }
        final capacity = selected.fold<int>(0, (sum, row) => sum + (row['capacity'] as int));
        if (capacity < partySize) throw StateError('Selected tables seat $capacity guests, but this reservation needs $partySize. Select another table.');
        final start = reservationAt.toUtc().millisecondsSinceEpoch;
        final end = start + durationMinutes * 60000;
        final overlapping = await txn.query('dining_table_reservations',
          columns: ['id', 'table_id', 'table_ids_json'],
          where: "status IN ('booked', 'seated') AND reservation_at_utc_ms < ? AND reservation_at_utc_ms + duration_minutes * 60000 > ?",
          whereArgs: [end, start]);
        for (final reservation in overlapping) {
          final assigned = <String>{
            if (reservation['table_id'] != null) reservation['table_id'] as String,
            ...((jsonDecode(reservation['table_ids_json'] as String? ?? '[]') as List).whereType<String>()),
          };
          if (assigned.intersection(selectedIds.toSet()).isNotEmpty) {
            throw StateError('One of the selected tables already has a reservation at that time.');
          }
        }
      }
      final id = _id(), now = _now(), at = reservationAt.toUtc().millisecondsSinceEpoch;
      final tableIdsJson = jsonEncode(selectedIds);
      final payload = {'id': id, 'guest_name': guest, 'guest_phone': guestPhone?.trim(),
        'party_size': partySize, 'reservation_at_utc_ms': at, 'duration_minutes': durationMinutes,
        'status': 'booked', 'table_id': primaryTableId, 'table_ids_json': tableIdsJson,
        'notes': notes?.trim(), 'idempotency_key': idempotencyKey};
      await txn.insert('dining_table_reservations', {
        ...payload, 'created_by_user_id': actor.user.id, 'created_at_utc_ms': now, 'updated_at_utc_ms': now,
      });
      await _auditAndQueue(txn, actor, action: 'table_reservation_created',
        entityType: 'dining_table_reservation', entityId: id, payload: payload, key: 'table-reservation');
      return id;
    });
  }

  Future<List<Map<String, Object?>>> getReservations({required AuthSession actor, DateTime? from, DateTime? to}) async {
    final db = await database.database;
    await db.transaction((txn) async {
      await _requireActive(txn, actor);
      if (!actor.can(PosPermission.viewTables)) {
        throw const AuthException('You do not have permission to view reservations.');
      }
    });
    final start = (from ?? DateTime.now()).toUtc().millisecondsSinceEpoch;
    final end = (to ?? DateTime.now().add(const Duration(days: 7))).toUtc().millisecondsSinceEpoch;
    final rows = await db.query('dining_table_reservations',
      where: 'reservation_at_utc_ms BETWEEN ? AND ?', whereArgs: [start, end],
      orderBy: 'reservation_at_utc_ms');
    final result = <Map<String, Object?>>[];
    for (final row in rows) {
      final ids = <String>{
        if (row['table_id'] != null) row['table_id'] as String,
        ...((jsonDecode(row['table_ids_json'] as String? ?? '[]') as List).whereType<String>()),
      }.toList();
      var names = <String>[];
      if (ids.isNotEmpty) {
        final placeholders = List.filled(ids.length, '?').join(',');
        final assigned = await db.rawQuery(
          'SELECT name FROM dining_tables WHERE id IN ($placeholders) ORDER BY name', ids);
        names = assigned.map((item) => item['name'] as String).toList();
      }
      result.add({...row, 'table_ids': ids, 'table_names': names, 'table_name': names.join(', ')});
    }
    return result;
  }

  Future<void> updateReservationStatus({required AuthSession actor, required String reservationId, required String status}) async {
    if (!['seated', 'completed', 'cancelled', 'no_show'].contains(status)) throw ArgumentError('Invalid reservation status.');
    final db = await database.database;
    await db.transaction((txn) async {
      await _requireManage(txn, actor);
      final allowedCurrentStatuses = status == 'seated'
          ? ['booked'] : (status == 'completed' ? ['seated'] : ['booked']);
      final rows = await txn.query('dining_table_reservations',
        where: "id = ? AND status IN (${List.filled(allowedCurrentStatuses.length, '?').join(',')})",
        whereArgs: [reservationId, ...allowedCurrentStatuses], limit: 1);
      if (rows.isEmpty) throw StateError('Reservation cannot transition to $status from its current status.');
      final now = _now();
      await txn.update('dining_table_reservations', {'status': status, 'updated_at_utc_ms': now},
        where: 'id = ?', whereArgs: [reservationId]);
      await _auditAndQueue(txn, actor, action: 'table_reservation_$status',
        entityType: 'dining_table_reservation', entityId: reservationId,
        payload: {'id': reservationId, 'status': status, 'updated_at_utc_ms': now}, key: 'table-reservation-status');
    });
  }

  Future<List<Map<String, Object?>>> getAvailableTables({required AuthSession actor}) async {
    final db = await database.database;
    return db.transaction((txn) async {
      await _requireActive(txn, actor);
      if (!actor.can(PosPermission.viewTables)) {
        throw const AuthException('You do not have permission to view available tables.');
      }
      final now = _now();
      final walkInWindowEnd = now + 90 * 60 * 1000;
      return txn.rawQuery("""
      SELECT t.id, t.name, t.capacity FROM dining_tables t
      WHERE t.is_active = 1 AND t.operational_status = 'ready'
        AND NOT EXISTS (
          SELECT 1 FROM orders o WHERE o.status NOT IN ('completed','cancelled')
            AND o.table_id IN (SELECT member.id FROM dining_tables selected
              JOIN dining_tables member ON member.id = selected.id
                OR (selected.merge_group_id IS NOT NULL AND member.merge_group_id = selected.merge_group_id)
              WHERE selected.id = t.id)
        )
        AND NOT EXISTS (
          SELECT 1 FROM dining_table_reservations r
          WHERE (r.status = 'seated'
            OR (r.status = 'booked'
              AND r.reservation_at_utc_ms < ?
              AND r.reservation_at_utc_ms + r.duration_minutes * 60000 > ?))
            AND (
              r.table_id IN (SELECT member.id FROM dining_tables selected
                JOIN dining_tables member ON member.id = selected.id
                  OR (selected.merge_group_id IS NOT NULL AND member.merge_group_id = selected.merge_group_id)
                WHERE selected.id = t.id)
              OR EXISTS (
                SELECT 1 FROM json_each(COALESCE(r.table_ids_json, '[]')) assigned
                WHERE assigned.value IN (SELECT member.id FROM dining_tables selected
                  JOIN dining_tables member ON member.id = selected.id
                    OR (selected.merge_group_id IS NOT NULL AND member.merge_group_id = selected.merge_group_id)
                  WHERE selected.id = t.id)
              )
            )
        )
      ORDER BY t.sort_order, t.name
    """, [walkInWindowEnd, now]);
    });
  }
}
).firstMatch(b['name'] as String)!.group(0)!);
      final byNumber = aNumber.compareTo(bNumber);
      if (byNumber != 0) return byNumber;
      final bySort = (a['sort_order'] as int).compareTo(b['sort_order'] as int);
      return bySort != 0 ? bySort : (a['id'] as String).compareTo(b['id'] as String);
    });
    for (final row in standardRows) {
      final id = row['id'] as String;
      await txn.update('dining_tables', {'name': '__table_sequence_tmp__$id'}, where: 'id = ?', whereArgs: [id]);
    }
    for (var index = 0; index < standardRows.length; index++) {
      final row = standardRows[index];
      final id = row['id'] as String;
      final nextName = 'Table ${index + 1}';
      await txn.update('dining_tables', {'name': nextName}, where: 'id = ?', whereArgs: [id]);
      if (row['name'] != nextName) {
        await _auditAndQueue(txn, actor, action: 'dining_table_renumbered',
          entityType: 'dining_table', entityId: id,
          payload: {'id': id, 'name': nextName, 'capacity': row['capacity'],
            'section_id': row['section_id'], 'shape': row['shape'],
            'position_x': row['position_x'], 'position_y': row['position_y'],
            'assigned_server_user_id': row['assigned_server_user_id'], 'is_active': true},
          key: 'dining-table-renumber');
      }
    }
  }

  Future<List<Map<String, Object?>>> getAssignableServers({required AuthSession actor}) async {
    final db = await database.database;
    return db.transaction((txn) async {
      await _requireViewTables(txn, actor);
      return txn.rawQuery("SELECT u.id, u.display_name FROM users u LEFT JOIN staff_role_overrides r ON r.user_id = u.id WHERE u.is_active = 1 AND (u.role = 'server' OR r.role = 'server') ORDER BY u.display_name COLLATE NOCASE");
    });
  }

  Future<List<Map<String, Object?>>> getSections({required AuthSession actor}) async {
    final db = await database.database;
    return db.transaction((txn) async {
      await _requireViewTables(txn, actor);
      return txn.query('dining_table_sections', where: 'is_active = 1', orderBy: 'sort_order, name');
    });
  }

  Future<String> saveSection({required AuthSession actor, String? id, required String name}) async {
    final clean = name.trim();
    if (clean.isEmpty) throw ArgumentError('Enter a floor or section name.');
    final db = await database.database;
    return db.transaction((txn) async {
      await _requireManage(txn, actor);
      final sectionId = id ?? _id(), now = _now();
      await txn.insert('dining_table_sections', {
        'id': sectionId, 'name': clean, 'sort_order': 0, 'is_active': 1,
        'created_at_utc_ms': now, 'updated_at_utc_ms': now,
      }, conflictAlgorithm: id == null ? ConflictAlgorithm.abort : ConflictAlgorithm.replace);
      await _auditAndQueue(txn, actor, action: 'dining_section_saved',
        entityType: 'dining_table_section', entityId: sectionId,
        payload: {'id': sectionId, 'name': clean, 'is_active': true}, key: 'dining-section');
      return sectionId;
    });
  }

  Future<List<Map<String, Object?>>> getTables({required AuthSession actor, String? sectionId}) async {
    final db = await database.database;
    return db.transaction((txn) async {
      await _requireViewTables(txn, actor);
      final rows = await txn.rawQuery('''
      SELECT t.id, t.name, t.capacity, t.is_active, t.sort_order,
        t.section_id, s.name AS section_name, t.operational_status, t.shape,
        t.position_x, t.position_y, t.assigned_server_user_id, server.display_name AS assigned_server_name, t.merge_group_id,
        o.id AS active_order_id, o.order_number AS active_order_number,
        o.total_paise AS active_order_total, o.payment_status,
        r.id AS reservation_id, r.guest_name AS reserved_guest,
        r.party_size AS reserved_party_size, r.reservation_at_utc_ms, r.status AS reservation_status
      FROM dining_tables t
      LEFT JOIN dining_table_sections s ON s.id = t.section_id
      LEFT JOIN users server ON server.id = t.assigned_server_user_id
      LEFT JOIN orders o ON
        (o.table_id = t.id OR (t.merge_group_id IS NOT NULL AND o.table_id IN
          (SELECT member.id FROM dining_tables member WHERE member.merge_group_id = t.merge_group_id)))
        AND o.status NOT IN ('completed', 'cancelled')
      LEFT JOIN dining_table_reservations r ON
        (r.table_id = t.id OR EXISTS (
          SELECT 1 FROM json_each(COALESCE(r.table_ids_json, '[]')) assigned
          WHERE assigned.value = t.id
        ))
        AND (r.status = 'seated' OR
          (r.status = 'booked' AND r.reservation_at_utc_ms BETWEEN ? AND ?))
      WHERE t.is_active = 1 AND (? IS NULL OR t.section_id = ?)
      GROUP BY t.id
      ORDER BY s.sort_order, t.sort_order, t.name
    ''', [_now() - 30 * 60 * 1000, _now() + 3 * 60 * 60 * 1000, sectionId, sectionId]);
      if (actor.can(PosPermission.viewBillAmounts)) return rows;
      return rows.map((row) {
        final safe = Map<String, Object?>.from(row);
        safe.remove('active_order_total');
        safe.remove('payment_status');
        return safe;
      }).toList();
    });
  }

  Future<String> saveTable({required AuthSession actor, String? id,
    required String name, required int capacity, String? sectionId,
    String shape = 'rectangle', double positionX = 0, double positionY = 0, String? assignedServerUserId}) async {
    final cleanName = name.trim();
    if (cleanName.isEmpty) throw ArgumentError('Enter a table name.');
    if (capacity < 1 || capacity > 50) throw ArgumentError('Capacity must be between 1 and 50.');
    if (!['rectangle', 'round', 'square'].contains(shape)) throw ArgumentError('Invalid table shape.');
    if (!positionX.isFinite || !positionY.isFinite || positionX < 0 || positionX > 1 || positionY < 0 || positionY > 1) {
      throw ArgumentError('Floor-plan positions must be between 0 and 1.');
    }
    final db = await database.database;
    return db.transaction((txn) async {
      await _requireManage(txn, actor);
      if (sectionId != null) {
        final section = await txn.query('dining_table_sections', columns: ['id'],
          where: 'id = ? AND is_active = 1', whereArgs: [sectionId], limit: 1);
        if (section.isEmpty) throw StateError('Selected floor or section is unavailable.');
      }
      // Names are globally unique, including soft-deleted rows. Reuse the
      // existing row/ID when a deleted table name is created again.
      final namedRows = id == null
          ? await txn.query('dining_tables', where: 'name = ?', whereArgs: [cleanName], limit: 1)
          : <Map<String, Object?>>[];
      final tableId = id ?? (namedRows.isNotEmpty ? namedRows.single['id'] as String : _id());
      final existing = await txn.query('dining_tables', where: 'id = ?', whereArgs: [tableId], limit: 1);
      final payload = <String, Object?>{
        'id': tableId, 'name': cleanName, 'capacity': capacity,
        'section_id': sectionId ?? 'default-main-floor', 'shape': shape,
        'position_x': positionX, 'position_y': positionY, 'assigned_server_user_id': assignedServerUserId, 'is_active': true,
      };
      if (existing.isEmpty) {
        await txn.insert('dining_tables', {
          'id': tableId, 'name': cleanName, 'capacity': capacity, 'is_active': 1,
          'sort_order': 0, 'section_id': sectionId ?? 'default-main-floor',
          'shape': shape, 'position_x': positionX, 'position_y': positionY,
          'assigned_server_user_id': assignedServerUserId, 'operational_status': 'ready',
        });
      } else {
        await txn.update('dining_tables', {
          'name': cleanName, 'capacity': capacity, 'section_id': sectionId,
          'shape': shape, 'position_x': positionX, 'position_y': positionY,
          'assigned_server_user_id': assignedServerUserId,
          'is_active': 1,
          'operational_status': 'ready',
        }, where: 'id = ?', whereArgs: [tableId]);
      }
      await _auditAndQueue(txn, actor,
        action: existing.isEmpty ? 'dining_table_created' : 'dining_table_updated',
        entityType: 'dining_table', entityId: tableId, payload: payload, key: 'dining-table');
      return tableId;
    });
  }

  Future<int> createTablesBulk({required AuthSession actor, required List<Map<String, Object?>> tables}) async {
    if (tables.isEmpty) throw ArgumentError('Configure at least one table.');
    final db = await database.database;
    return db.transaction((txn) async {
      await _requireManage(txn, actor);
      final names = <String>{};
      for (final table in tables) {
        final name = (table['name'] as String).trim();
        final capacity = table['capacity'] as int;
        final shape = table['shape'] as String;
        final x = table['position_x'] as double, y = table['position_y'] as double;
        if (name.isEmpty || !names.add(name.toLowerCase())) throw ArgumentError('Table names must be non-empty and unique.');
        if (capacity < 1 || capacity > 50) throw ArgumentError('Capacity must be between 1 and 50.');
        if (!['rectangle', 'round', 'square'].contains(shape)) throw ArgumentError('Invalid table shape.');
        if (!x.isFinite || !y.isFinite || x < 0 || x > 1 || y < 0 || y > 1) throw ArgumentError('Floor-plan positions must be between 0 and 1.');
      }
      final existing = await txn.query('dining_tables', columns: ['name'], where: 'is_active = 1');
      final existingNames = existing.map((row) => (row['name'] as String).toLowerCase()).toSet();
      final duplicates = names.intersection(existingNames);
      if (duplicates.isNotEmpty) throw StateError('Table name already exists: ${duplicates.first}. Choose a different prefix or starting number.');
      final sectionId = tables.first['section_id'] as String?;
      if (tables.any((t) => t['section_id'] != sectionId)) throw ArgumentError('Bulk-created tables must belong to one floor or section.');
      if (sectionId != null && sectionId != 'default-main-floor') {
        final section = await txn.query('dining_table_sections', columns: ['id'], where: 'id = ? AND is_active = 1', whereArgs: [sectionId], limit: 1);
        if (section.isEmpty) throw StateError('Selected floor or section is unavailable.');
      }
      for (final table in tables) {
        final name = (table['name'] as String).trim();
        final prior = await txn.query('dining_tables', where: 'name = ?', whereArgs: [name], limit: 1);
        final id = prior.isEmpty ? _id() : prior.single['id'] as String;
        final payload = <String, Object?>{
          'id': id, 'name': name, 'capacity': table['capacity'],
          'section_id': sectionId ?? 'default-main-floor',
          'shape': table['shape'], 'position_x': table['position_x'],
          'position_y': table['position_y'], 'assigned_server_user_id': null,
          'is_active': true,
        };
        final row = {
          'id': id, 'name': name, 'capacity': table['capacity'], 'is_active': 1,
          'sort_order': 0, 'section_id': sectionId ?? 'default-main-floor',
          'shape': table['shape'], 'position_x': table['position_x'],
          'position_y': table['position_y'], 'assigned_server_user_id': null,
          'operational_status': 'ready',
        };
        if (prior.isEmpty) {
          await txn.insert('dining_tables', row);
        } else {
          await txn.update('dining_tables', row, where: 'id = ?', whereArgs: [id]);
        }
        await _auditAndQueue(txn, actor, action: 'dining_table_created',
          entityType: 'dining_table', entityId: id, payload: payload, key: 'dining-table');
      }
      return tables.length;
    });
  }

  Future<void> assignServer({required AuthSession actor, required String tableId, String? serverUserId}) async {
    final db = await database.database;
    await db.transaction((txn) async {
      await _requireManage(txn, actor);
      final table = await txn.query('dining_tables', where: 'id = ?', whereArgs: [tableId], limit: 1);
      if (table.isEmpty) throw StateError('Dining table not found.');
      if (serverUserId != null) {
        final server = await txn.rawQuery("SELECT u.id FROM users u LEFT JOIN staff_role_overrides r ON r.user_id = u.id WHERE u.id = ? AND u.is_active = 1 AND (u.role = 'server' OR r.role = 'server')", [serverUserId]);
        if (server.isEmpty) throw StateError('Choose an active server account.');
      }
      await txn.update('dining_tables', {'assigned_server_user_id': serverUserId}, where: 'id = ?', whereArgs: [tableId]);
      await _auditAndQueue(txn, actor, action: 'dining_table_server_assigned', entityType: 'dining_table', entityId: tableId, payload: {'id': tableId, 'assigned_server_user_id': serverUserId}, key: 'dining-table-server');
    });
  }

  Future<void> mergeTables({required AuthSession actor, required String primaryTableId, required List<String> tableIds}) async {
    final ids = {...tableIds, primaryTableId};
    if (ids.length < 2) throw ArgumentError('Select at least two tables to merge.');
    final db = await database.database;
    await db.transaction((txn) async {
      await _requireManage(txn, actor);
      final placeholders = List.filled(ids.length, '?').join(',');
      final rows = await txn.rawQuery('SELECT id, is_active FROM dining_tables WHERE id IN ($placeholders)', ids.toList());
      if (rows.length != ids.length || rows.any((r) => r['is_active'] != 1)) throw StateError('All selected tables must exist and be active.');
      final existing = await txn.rawQuery('SELECT DISTINCT merge_group_id FROM dining_tables WHERE id IN ($placeholders) AND merge_group_id IS NOT NULL', ids.toList());
      if (existing.isNotEmpty) throw StateError('Split the existing table group before merging these tables.');
      final notReady = await txn.query('dining_tables', columns: ['id'],
        where: "id IN ($placeholders) AND operational_status != 'ready'", whereArgs: ids.toList(), limit: 1);
      if (notReady.isNotEmpty) throw StateError('Only clean, available tables can be merged.');
      final activeOrders = await txn.query('orders', columns: ['id'],
        where: "table_id IN ($placeholders) AND status NOT IN ('completed','cancelled')",
        whereArgs: ids.toList(), limit: 1);
      if (activeOrders.isNotEmpty) throw StateError('Complete or transfer active orders before merging tables.');
      final reservationIds = ids.toList();
      final reservations = await txn.rawQuery("""
        SELECT id FROM dining_table_reservations
        WHERE status IN ('booked','seated') AND (
          table_id IN ($placeholders) OR EXISTS (
            SELECT 1 FROM json_each(COALESCE(table_ids_json, '[]')) assigned
            WHERE assigned.value IN ($placeholders)
          )
        ) LIMIT 1
      """, [...reservationIds, ...reservationIds]);
      if (reservations.isNotEmpty) throw StateError('Cancel, complete or reassign reservations before merging tables.');
      final groupId = _id(), now = _now();
      await txn.insert('dining_table_groups', {'id': groupId, 'primary_table_id': primaryTableId, 'name': null, 'created_by_user_id': actor.user.id, 'created_at_utc_ms': now, 'updated_at_utc_ms': now});
      await txn.update('dining_tables', {'merge_group_id': groupId}, where: 'id IN ($placeholders)', whereArgs: ids.toList());
      for (final id in ids) { await _auditAndQueue(txn, actor, action: 'dining_table_merged', entityType: 'dining_table', entityId: id, payload: {'id': id, 'merge_group_id': groupId, 'primary_table_id': primaryTableId}, key: 'dining-table-merge'); }
    });
  }

  Future<void> splitTableGroup({required AuthSession actor, required String tableId}) async {
    final db = await database.database;
    await db.transaction((txn) async {
      await _requireManage(txn, actor);
      final rows = await txn.query('dining_tables', columns: ['merge_group_id'], where: 'id = ?', whereArgs: [tableId], limit: 1);
      if (rows.isEmpty) throw StateError('Dining table not found.');
      final groupId = rows.single['merge_group_id'] as String?;
      if (groupId == null) throw StateError('This table is not part of a merged group.');
      final members = await txn.query('dining_tables', columns: ['id'], where: 'merge_group_id = ?', whereArgs: [groupId]);
      await txn.update('dining_tables', {'merge_group_id': null}, where: 'merge_group_id = ?', whereArgs: [groupId]);
      await txn.delete('dining_table_groups', where: 'id = ?', whereArgs: [groupId]);
      for (final member in members) { final id = member['id'] as String; await _auditAndQueue(txn, actor, action: 'dining_table_split', entityType: 'dining_table', entityId: id, payload: {'id': id, 'merge_group_id': null}, key: 'dining-table-split'); }
    });
  }

  /// Soft-deletes a table so other terminals can receive the tombstone.
  /// Active orders, reservations, and merged groups must be resolved first.
  Future<void> deleteTable({required AuthSession actor, required String tableId}) async {
    final db = await database.database;
    await db.transaction((txn) async {
      await _requireManage(txn, actor);
      final rows = await txn.query('dining_tables', where: 'id = ?', whereArgs: [tableId], limit: 1);
      if (rows.isEmpty || rows.single['is_active'] != 1) throw StateError('Dining table not found.');
      final groupId = rows.single['merge_group_id'] as String?;
      if (groupId != null) throw StateError('Split the merged table group before deleting a table.');
      final occupied = await txn.query('orders', columns: ['id'],
        where: "table_id = ? AND status NOT IN ('completed','cancelled')",
        whereArgs: [tableId], limit: 1);
      if (occupied.isNotEmpty) throw StateError('Complete or transfer the active order before deleting this table.');
      final reserved = await txn.rawQuery("""
        SELECT id FROM dining_table_reservations
        WHERE status IN ('booked','seated') AND (
          table_id = ? OR EXISTS (
            SELECT 1 FROM json_each(COALESCE(table_ids_json, '[]')) assigned
            WHERE assigned.value = ?
          )
        ) LIMIT 1
      """, [tableId, tableId]);
      if (reserved.isNotEmpty) throw StateError('Cancel or complete the active reservation before deleting this table.');
      await txn.update('dining_tables', {'is_active': 0}, where: 'id = ?', whereArgs: [tableId]);
      await _auditAndQueue(txn, actor, action: 'dining_table_deleted',
        entityType: 'dining_table', entityId: tableId,
        payload: {'id': tableId, 'is_active': false}, key: 'dining-table-delete');
    });
  }

  Future<void> setTableActive({required AuthSession actor, required String tableId, required bool active}) async {
    final db = await database.database;
    await db.transaction((txn) async {
      await _requireManage(txn, actor);
      final rows = await txn.query('dining_tables', where: 'id = ?', whereArgs: [tableId], limit: 1);
      if (rows.isEmpty) throw StateError('Dining table not found.');
      if (!active) {
        final groupId = rows.single['merge_group_id'] as String?;
        final occupied = await txn.rawQuery("""
          SELECT id FROM orders WHERE status NOT IN ('completed','cancelled')
            AND table_id IN (SELECT id FROM dining_tables WHERE id = ? OR (? IS NOT NULL AND merge_group_id = ?))
          LIMIT 1
        """, [tableId, groupId, groupId]);
        if (occupied.isNotEmpty) throw StateError('Complete or transfer the merged group order before deactivating this table.');
        final reserved = await txn.rawQuery("""
          SELECT id FROM dining_table_reservations
          WHERE status IN ('booked','seated') AND (
            table_id IN (SELECT id FROM dining_tables WHERE id = ? OR (? IS NOT NULL AND merge_group_id = ?))
            OR EXISTS (
              SELECT 1 FROM json_each(COALESCE(table_ids_json, '[]')) assigned
              WHERE assigned.value IN (
                SELECT id FROM dining_tables WHERE id = ? OR (? IS NOT NULL AND merge_group_id = ?)
              )
            )
          ) LIMIT 1
        """, [tableId, groupId, groupId, tableId, groupId, groupId]);
        if (reserved.isNotEmpty) throw StateError('Cancel or complete the merged group reservation before deactivating this table.');
      }
      await txn.update('dining_tables', {'is_active': active ? 1 : 0}, where: 'id = ?', whereArgs: [tableId]);
      await _auditAndQueue(txn, actor, action: active ? 'dining_table_activated' : 'dining_table_deactivated',
        entityType: 'dining_table', entityId: tableId, payload: {'id': tableId, 'is_active': active}, key: 'dining-table');
    });
  }

  Future<void> setOperationalStatus({required AuthSession actor, required String tableId, required String status}) async {
    if (!['ready', 'cleaning', 'blocked'].contains(status)) throw ArgumentError('Invalid table status.');
    final db = await database.database;
    await db.transaction((txn) async {
      await _requireManage(txn, actor);
      final table = await txn.query('dining_tables', where: 'id = ?', whereArgs: [tableId], limit: 1);
      if (table.isEmpty) throw StateError('Dining table not found.');
      if (status != 'ready') {
        final groupId = table.single['merge_group_id'] as String?;
        final occupied = await txn.rawQuery("""
          SELECT id FROM orders WHERE status NOT IN ('completed','cancelled')
            AND table_id IN (SELECT id FROM dining_tables WHERE id = ? OR (? IS NOT NULL AND merge_group_id = ?))
          LIMIT 1
        """, [tableId, groupId, groupId]);
        if (occupied.isNotEmpty) throw StateError('An active order is attached to this table group. Complete or transfer it first.');
        final reserved = await txn.rawQuery("""
          SELECT id FROM dining_table_reservations
          WHERE status IN ('booked','seated') AND (
            table_id IN (SELECT id FROM dining_tables WHERE id = ? OR (? IS NOT NULL AND merge_group_id = ?))
            OR EXISTS (
              SELECT 1 FROM json_each(COALESCE(table_ids_json, '[]')) assigned
              WHERE assigned.value IN (
                SELECT id FROM dining_tables WHERE id = ? OR (? IS NOT NULL AND merge_group_id = ?)
              )
            )
          ) LIMIT 1
        """, [tableId, groupId, groupId, tableId, groupId, groupId]);
        if (reserved.isNotEmpty) throw StateError('A reservation is attached to this table group. Complete or reassign it first.');
      }
      await txn.update('dining_tables', {'operational_status': status}, where: 'id = ?', whereArgs: [tableId]);
      await _auditAndQueue(txn, actor, action: 'dining_table_status_changed',
        entityType: 'dining_table', entityId: tableId, payload: {'id': tableId, 'operational_status': status}, key: 'dining-table-status');
    });
  }

  Future<void> transferActiveOrder({required AuthSession actor, required String fromTableId, required String toTableId}) async {
    if (fromTableId == toTableId) throw ArgumentError('Choose a different destination table.');
    final db = await database.database;
    await db.transaction((txn) async {
      await _requireManage(txn, actor);
      final sourceTable = await txn.query('dining_tables', where: 'id = ?', whereArgs: [fromTableId], limit: 1);
      final destination = await txn.query('dining_tables', where: "id = ? AND is_active = 1 AND operational_status = 'ready'",
        whereArgs: [toTableId], limit: 1);
      if (sourceTable.isEmpty || destination.isEmpty) throw StateError('Source or destination table is unavailable.');
      final sourceGroup = sourceTable.single['merge_group_id'] as String?;
      final destinationGroup = destination.single['merge_group_id'] as String?;
      if (destinationGroup != null) {
        final unavailableMember = await txn.query('dining_tables', columns: ['id'],
          where: "merge_group_id = ? AND (is_active != 1 OR operational_status != 'ready')",
          whereArgs: [destinationGroup], limit: 1);
        if (unavailableMember.isNotEmpty) throw StateError('Every table in the destination group must be active and ready.');
      }
      final sourceOrders = await txn.rawQuery("""
        SELECT o.* FROM orders o WHERE o.status NOT IN ('completed','cancelled')
          AND o.table_id IN (SELECT id FROM dining_tables WHERE id = ? OR (? IS NOT NULL AND merge_group_id = ?))
        LIMIT 2
      """, [fromTableId, sourceGroup, sourceGroup]);
      if (sourceOrders.length != 1) throw StateError(sourceOrders.isEmpty ? 'No active order to transfer.' : 'Multiple active orders found; transfer is blocked for safety.');
      final occupied = await txn.rawQuery("""
        SELECT o.id FROM orders o WHERE o.status NOT IN ('completed','cancelled')
          AND o.table_id IN (SELECT id FROM dining_tables WHERE id = ? OR (? IS NOT NULL AND merge_group_id = ?))
        LIMIT 1
      """, [toTableId, destinationGroup, destinationGroup]);
      if (occupied.isNotEmpty) throw StateError('Destination table group is already occupied.');
      final destinationPrimary = destinationGroup == null ? toTableId :
        (await txn.query('dining_table_groups', columns: ['primary_table_id'], where: 'id = ?', whereArgs: [destinationGroup], limit: 1)).first['primary_table_id'] as String;
      final now = _now(), orderId = sourceOrders.single['id'] as String;
      await txn.update('orders', {'table_id': destinationPrimary, 'updated_at_utc_ms': now}, where: 'id = ?', whereArgs: [orderId]);
      await _auditAndQueue(txn, actor, action: 'dining_order_transferred',
        entityType: 'order', entityId: orderId,
        payload: {'id': orderId, 'from_table_id': fromTableId, 'table_id': destinationPrimary, 'updated_at_utc_ms': now},
        key: 'dining-order-transfer');
    });
  }

  Future<String> createReservation({required AuthSession actor, required String idempotencyKey,
    required String guestName, String? guestPhone, required int partySize,
    required DateTime reservationAt, int durationMinutes = 90, String? tableId,
    List<String>? tableIds, String? notes}) async {
    final guest = guestName.trim();
    if (guest.isEmpty) throw ArgumentError('Guest name is required.');
    if (partySize < 1 || partySize > 50) throw ArgumentError('Party size must be between 1 and 50.');
    if (reservationAt.isBefore(DateTime.now().subtract(const Duration(minutes: 5)))) throw ArgumentError('Reservation time must be in the future.');
    if (durationMinutes < 15 || durationMinutes > 720) throw ArgumentError('Duration must be between 15 and 720 minutes.');
    if (idempotencyKey.trim().isEmpty) throw ArgumentError('Reservation request key is required.');
    final selectedIds = <String>{...?tableIds, if (tableId != null) tableId}.toList();
    final db = await database.database;
    return db.transaction((txn) async {
      await _requireManage(txn, actor);
      final prior = await txn.query('dining_table_reservations', where: 'idempotency_key = ?', whereArgs: [idempotencyKey], limit: 1);
      if (prior.isNotEmpty) return prior.single['id'] as String;
      var primaryTableId = selectedIds.isEmpty ? null : selectedIds.first;
      if (selectedIds.isNotEmpty) {
        final placeholders = List.filled(selectedIds.length, '?').join(',');
        final selected = await txn.rawQuery(
          "SELECT id, capacity FROM dining_tables WHERE id IN ($placeholders) AND is_active = 1 AND operational_status = 'ready'",
          selectedIds);
        if (selected.length != selectedIds.length) throw StateError('One or more selected tables are unavailable.');
        final selectedPlaceholders = List.filled(selectedIds.length, '?').join(',');
        final occupied = await txn.rawQuery('''
          SELECT id FROM orders
          WHERE status NOT IN ('completed', 'cancelled')
            AND table_id IN (
              SELECT id FROM dining_tables
              WHERE id IN ($selectedPlaceholders)
                OR merge_group_id IN (
                  SELECT merge_group_id FROM dining_tables
                  WHERE id IN ($selectedPlaceholders) AND merge_group_id IS NOT NULL
                )
            )
          LIMIT 1
        ''', [...selectedIds, ...selectedIds]);
        if (occupied.isNotEmpty) {
          throw StateError('One or more selected tables already have an active order.');
        }
        final capacity = selected.fold<int>(0, (sum, row) => sum + (row['capacity'] as int));
        if (capacity < partySize) throw StateError('Selected tables seat $capacity guests, but this reservation needs $partySize. Select another table.');
        final start = reservationAt.toUtc().millisecondsSinceEpoch;
        final end = start + durationMinutes * 60000;
        final overlapping = await txn.query('dining_table_reservations',
          columns: ['id', 'table_id', 'table_ids_json'],
          where: "status IN ('booked', 'seated') AND reservation_at_utc_ms < ? AND reservation_at_utc_ms + duration_minutes * 60000 > ?",
          whereArgs: [end, start]);
        for (final reservation in overlapping) {
          final assigned = <String>{
            if (reservation['table_id'] != null) reservation['table_id'] as String,
            ...((jsonDecode(reservation['table_ids_json'] as String? ?? '[]') as List).whereType<String>()),
          };
          if (assigned.intersection(selectedIds.toSet()).isNotEmpty) {
            throw StateError('One of the selected tables already has a reservation at that time.');
          }
        }
      }
      final id = _id(), now = _now(), at = reservationAt.toUtc().millisecondsSinceEpoch;
      final tableIdsJson = jsonEncode(selectedIds);
      final payload = {'id': id, 'guest_name': guest, 'guest_phone': guestPhone?.trim(),
        'party_size': partySize, 'reservation_at_utc_ms': at, 'duration_minutes': durationMinutes,
        'status': 'booked', 'table_id': primaryTableId, 'table_ids_json': tableIdsJson,
        'notes': notes?.trim(), 'idempotency_key': idempotencyKey};
      await txn.insert('dining_table_reservations', {
        ...payload, 'created_by_user_id': actor.user.id, 'created_at_utc_ms': now, 'updated_at_utc_ms': now,
      });
      await _auditAndQueue(txn, actor, action: 'table_reservation_created',
        entityType: 'dining_table_reservation', entityId: id, payload: payload, key: 'table-reservation');
      return id;
    });
  }

  Future<List<Map<String, Object?>>> getReservations({required AuthSession actor, DateTime? from, DateTime? to}) async {
    final db = await database.database;
    await db.transaction((txn) async {
      await _requireActive(txn, actor);
      if (!actor.can(PosPermission.viewTables)) {
        throw const AuthException('You do not have permission to view reservations.');
      }
    });
    final start = (from ?? DateTime.now()).toUtc().millisecondsSinceEpoch;
    final end = (to ?? DateTime.now().add(const Duration(days: 7))).toUtc().millisecondsSinceEpoch;
    final rows = await db.query('dining_table_reservations',
      where: 'reservation_at_utc_ms BETWEEN ? AND ?', whereArgs: [start, end],
      orderBy: 'reservation_at_utc_ms');
    final result = <Map<String, Object?>>[];
    for (final row in rows) {
      final ids = <String>{
        if (row['table_id'] != null) row['table_id'] as String,
        ...((jsonDecode(row['table_ids_json'] as String? ?? '[]') as List).whereType<String>()),
      }.toList();
      var names = <String>[];
      if (ids.isNotEmpty) {
        final placeholders = List.filled(ids.length, '?').join(',');
        final assigned = await db.rawQuery(
          'SELECT name FROM dining_tables WHERE id IN ($placeholders) ORDER BY name', ids);
        names = assigned.map((item) => item['name'] as String).toList();
      }
      result.add({...row, 'table_ids': ids, 'table_names': names, 'table_name': names.join(', ')});
    }
    return result;
  }

  Future<void> updateReservationStatus({required AuthSession actor, required String reservationId, required String status}) async {
    if (!['seated', 'completed', 'cancelled', 'no_show'].contains(status)) throw ArgumentError('Invalid reservation status.');
    final db = await database.database;
    await db.transaction((txn) async {
      await _requireManage(txn, actor);
      final allowedCurrentStatuses = status == 'seated'
          ? ['booked'] : (status == 'completed' ? ['seated'] : ['booked']);
      final rows = await txn.query('dining_table_reservations',
        where: "id = ? AND status IN (${List.filled(allowedCurrentStatuses.length, '?').join(',')})",
        whereArgs: [reservationId, ...allowedCurrentStatuses], limit: 1);
      if (rows.isEmpty) throw StateError('Reservation cannot transition to $status from its current status.');
      final now = _now();
      await txn.update('dining_table_reservations', {'status': status, 'updated_at_utc_ms': now},
        where: 'id = ?', whereArgs: [reservationId]);
      await _auditAndQueue(txn, actor, action: 'table_reservation_$status',
        entityType: 'dining_table_reservation', entityId: reservationId,
        payload: {'id': reservationId, 'status': status, 'updated_at_utc_ms': now}, key: 'table-reservation-status');
    });
  }

  Future<List<Map<String, Object?>>> getAvailableTables({required AuthSession actor}) async {
    final db = await database.database;
    return db.transaction((txn) async {
      await _requireActive(txn, actor);
      if (!actor.can(PosPermission.viewTables)) {
        throw const AuthException('You do not have permission to view available tables.');
      }
      final now = _now();
      final walkInWindowEnd = now + 90 * 60 * 1000;
      return txn.rawQuery("""
      SELECT t.id, t.name, t.capacity FROM dining_tables t
      WHERE t.is_active = 1 AND t.operational_status = 'ready'
        AND NOT EXISTS (
          SELECT 1 FROM orders o WHERE o.status NOT IN ('completed','cancelled')
            AND o.table_id IN (SELECT member.id FROM dining_tables selected
              JOIN dining_tables member ON member.id = selected.id
                OR (selected.merge_group_id IS NOT NULL AND member.merge_group_id = selected.merge_group_id)
              WHERE selected.id = t.id)
        )
        AND NOT EXISTS (
          SELECT 1 FROM dining_table_reservations r
          WHERE (r.status = 'seated'
            OR (r.status = 'booked'
              AND r.reservation_at_utc_ms < ?
              AND r.reservation_at_utc_ms + r.duration_minutes * 60000 > ?))
            AND (
              r.table_id IN (SELECT member.id FROM dining_tables selected
                JOIN dining_tables member ON member.id = selected.id
                  OR (selected.merge_group_id IS NOT NULL AND member.merge_group_id = selected.merge_group_id)
                WHERE selected.id = t.id)
              OR EXISTS (
                SELECT 1 FROM json_each(COALESCE(r.table_ids_json, '[]')) assigned
                WHERE assigned.value IN (SELECT member.id FROM dining_tables selected
                  JOIN dining_tables member ON member.id = selected.id
                    OR (selected.merge_group_id IS NOT NULL AND member.merge_group_id = selected.merge_group_id)
                  WHERE selected.id = t.id)
              )
            )
        )
      ORDER BY t.sort_order, t.name
    """, [walkInWindowEnd, now]);
    });
  }
}
