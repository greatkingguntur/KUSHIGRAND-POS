import 'dart:convert';
import 'dart:math';

import 'package:sqflite/sqflite.dart';

import 'app_database.dart';
import 'auth_repository.dart';

class PurchaseLineInput {
  const PurchaseLineInput({
    required this.menuItemId,
    required this.quantityMilli,
    required this.unitCostPaise,
  });

  final String menuItemId;
  final int quantityMilli;
  final int unitCostPaise;
}

/// Supplier and goods-received operations. A purchase receipt and all stock
/// movements commit atomically, so a partial receipt can never be recorded.
class PurchaseRepository {
  PurchaseRepository(this._database);
  final AppDatabase _database;

  static String _id() {
    final random = Random.secure();
    return List.generate(32, (_) => random.nextInt(16).toRadixString(16)).join();
  }

  static int _now() => DateTime.now().toUtc().millisecondsSinceEpoch;

  Future<void> _authorize(Transaction txn, AuthSession actor) async {
    final users = await txn.query('users',
      columns: ['is_active'], where: 'id = ?', whereArgs: [actor.user.id], limit: 1);
    if (users.isEmpty || users.single['is_active'] != 1) {
      throw const AuthException('Your account is inactive or no longer exists. Sign in again.');
    }
    if (!actor.can(PosPermission.manageInventory)) {
      throw const AuthException('You do not have permission to manage purchases or inventory.');
    }
  }

  Future<String> saveSupplier({
    required AuthSession actor,
    String? id,
    required String name,
    String? phone,
    String? email,
    String? gstin,
    String? address,
    bool active = true,
  }) async {
    final cleanName = name.trim();
    if (cleanName.isEmpty || cleanName.length > 120) {
      throw ArgumentError('Supplier name is required and must be 120 characters or fewer.');
    }
    final cleanPhone = phone?.trim();
    final cleanEmail = email?.trim();
    final cleanGstin = gstin?.trim().toUpperCase();
    final cleanAddress = address?.trim();
    if (cleanEmail != null && cleanEmail.isNotEmpty &&
        !RegExp(r'^[^\s@]+@[^\s@]+\.[^\s@]+$').hasMatch(cleanEmail)) {
      throw ArgumentError('Enter a valid supplier email address.');
    }
    if (cleanGstin != null && cleanGstin.isNotEmpty &&
        !RegExp(r'^[0-9A-Z]{15}$').hasMatch(cleanGstin)) {
      throw ArgumentError('GSTIN must contain 15 letters or digits.');
    }
    final db = await _database.database;
    final supplierId = id ?? _id();
    final now = _now();
    await db.transaction((txn) async {
      await _authorize(txn, actor);
      final duplicates = await txn.query('suppliers', columns: ['id'],
        where: 'name = ? COLLATE NOCASE AND id != ?',
        whereArgs: [cleanName, supplierId], limit: 1);
      if (duplicates.isNotEmpty) throw ArgumentError('A supplier with this name already exists.');
      final values = {
        'name': cleanName, 'phone': cleanPhone?.isEmpty ?? true ? null : cleanPhone,
        'email': cleanEmail?.isEmpty ?? true ? null : cleanEmail,
        'gstin': cleanGstin?.isEmpty ?? true ? null : cleanGstin,
        'address': cleanAddress?.isEmpty ?? true ? null : cleanAddress,
        'is_active': active ? 1 : 0, 'updated_at_utc_ms': now,
      };
      if (id == null) {
        await txn.insert('suppliers', {
          'id': supplierId, ...values, 'created_at_utc_ms': now,
        });
      } else {
        final changed = await txn.update('suppliers', values,
          where: 'id = ?', whereArgs: [supplierId]);
        if (changed == 0) throw StateError('Supplier no longer exists.');
      }
      await txn.insert('audit_logs', {
        'id': _id(), 'actor_user_id': actor.user.id,
        'action': id == null ? 'supplier_created' : 'supplier_updated',
        'entity_type': 'supplier', 'entity_id': supplierId,
        'details_json': jsonEncode({'name': cleanName, 'active': active}),
        'created_at_utc_ms': now,
      });
      final supplier = (await txn.query('suppliers',
        where: 'id = ?', whereArgs: [supplierId], limit: 1)).single;
      final supplierPayload = <String, Object?>{
        'id': supplierId, 'name': supplier['name'],
        'phone': supplier['phone'], 'email': supplier['email'],
        'gstin': supplier['gstin'], 'address': supplier['address'],
        'is_active': supplier['is_active'] == 1,
        'created_at_utc_ms': supplier['created_at_utc_ms'],
        'updated_at_utc_ms': supplier['updated_at_utc_ms'],
      };
      await txn.insert('sync_queue', {
        'id': _id(), 'entity_type': 'supplier', 'entity_id': supplierId,
        'operation': 'upsert', 'payload_json': jsonEncode(supplierPayload),
        'idempotency_key': 'supplier:$supplierId:$now:${_id()}',
        'status': 'pending', 'attempt_count': 0,
        'created_at_utc_ms': now, 'updated_at_utc_ms': now,
      });
    });
    return supplierId;
  }

  Future<void> _authorizeRead(AuthSession actor) async {
    final db = await _database.database;
    await db.transaction((txn) => _authorize(txn, actor));
  }

  Future<List<Map<String, Object?>>> getSuppliers({
    required AuthSession actor, bool activeOnly = true,
  }) async {
    await _authorizeRead(actor);
    final db = await _database.database;
    return db.query('suppliers',
      where: activeOnly ? 'is_active = 1' : null,
      orderBy: 'name COLLATE NOCASE ASC');
  }

  /// Records a supplier invoice and receives all its lines in one transaction.
  /// Each receipt line creates one idempotent stock event for LAN replication.
  Future<String> receivePurchase({
    required AuthSession actor,
    required String supplierId,
    required String invoiceNumber,
    required List<PurchaseLineInput> lines,
    required String idempotencyKey,
  }) async {
    final invoice = invoiceNumber.trim();
    final key = idempotencyKey.trim();
    if (invoice.isEmpty || invoice.length > 80) {
      throw ArgumentError('Supplier invoice number is required and must be 80 characters or fewer.');
    }
    if (key.isEmpty) throw ArgumentError('An idempotency key is required.');
    if (lines.isEmpty) throw ArgumentError('Add at least one purchase item.');
    if (lines.length > 100) throw ArgumentError('A purchase can contain at most 100 lines.');
    final seenItems = <String>{};
    for (final line in lines) {
      if (line.quantityMilli <= 0 || line.quantityMilli > 1000000000 ||
          line.unitCostPaise < 0 || line.unitCostPaise > 1000000000) {
        throw ArgumentError('Purchase quantities and unit costs are outside the supported range.');
      }
      if (!seenItems.add(line.menuItemId)) {
        throw ArgumentError('Each stock item can appear only once on a supplier invoice.');
      }
    }
    final db = await _database.database;
    final purchaseId = _id();
    final now = _now();
    return db.transaction((txn) async {
      await _authorize(txn, actor);
      final prior = await txn.query('purchases',
        where: 'idempotency_key = ?', whereArgs: [key], limit: 1);
      if (prior.isNotEmpty) {
        final row = prior.single;
        if (row['supplier_id'] != supplierId || row['invoice_number'] != invoice) {
          throw StateError('This idempotency key was already used for a different purchase.');
        }
        final previousLines = await txn.query('purchase_items',
          where: 'purchase_id = ?', whereArgs: [row['id']]);
        final sameLines = previousLines.length == lines.length && lines.every((line) {
          final matches = previousLines.where((priorLine) =>
            priorLine['menu_item_id'] == line.menuItemId &&
            priorLine['quantity_milli'] == line.quantityMilli &&
            priorLine['unit_cost_paise'] == line.unitCostPaise);
          return matches.length == 1;
        });
        if (!sameLines) {
          throw StateError('This idempotency key was already used for a different purchase payload.');
        }
        return row['id'] as String;
      }
      final supplier = await txn.query('suppliers',
        where: 'id = ? AND is_active = 1', whereArgs: [supplierId], limit: 1);
      if (supplier.isEmpty) throw StateError('Choose an active supplier.');
      final duplicateInvoice = await txn.query('purchases', columns: ['id'],
        where: 'supplier_id = ? AND invoice_number = ? COLLATE NOCASE',
        whereArgs: [supplierId, invoice], limit: 1);
      if (duplicateInvoice.isNotEmpty) {
        throw StateError('This supplier invoice has already been recorded.');
      }

      final prepared = <Map<String, Object?>>[];
      var total = 0;
      for (final line in lines) {
        final items = await txn.query('menu_items',
          where: 'id = ? AND inventory_enabled = 1',
          whereArgs: [line.menuItemId], limit: 1);
        if (items.isEmpty) {
          throw StateError('Every purchase item must have inventory tracking enabled.');
        }
        final item = items.single;
        final sku = item['sku'] as String?;
        if (sku == null || sku.trim().isEmpty) {
          throw StateError('Assign a unique SKU to every purchased item before receiving stock for LAN synchronization.');
        }
        final lineTotal = (line.quantityMilli * line.unitCostPaise + 500) ~/ 1000;
        total += lineTotal;
        prepared.add({
          'line_id': _id(), 'menu_item_id': line.menuItemId,
          'sku': item['sku'] as String?, 'name': item['name'] as String,
          'quantity': line.quantityMilli, 'unit_cost': line.unitCostPaise,
          'line_total': lineTotal,
          'stock_before': item['stock_quantity_milli'] as int,
        });
      }
      await txn.insert('purchases', {
        'id': purchaseId, 'supplier_id': supplierId,
        'invoice_number': invoice, 'total_cost_paise': total,
        'idempotency_key': key, 'received_by_user_id': actor.user.id,
        'received_at_utc_ms': now,
      });
      await txn.insert('sync_queue', {
        'id': _id(), 'entity_type': 'purchase', 'entity_id': purchaseId,
        'operation': 'upsert',
        'payload_json': jsonEncode({
          'id': purchaseId, 'supplier_id': supplierId,
          'invoice_number': invoice, 'total_cost_paise': total,
          'received_at_utc_ms': now,
          'items': prepared.map((item) => <String, Object?>{
            'id': item['line_id'], 'sku': item['sku'],
            'name': item['name'], 'quantity_milli': item['quantity'],
            'unit_cost_paise': item['unit_cost'],
            'line_total_paise': item['line_total'],
          }).toList(),
        }),
        'idempotency_key': 'purchase:$purchaseId',
        'status': 'pending', 'attempt_count': 0,
        'created_at_utc_ms': now, 'updated_at_utc_ms': now,
      });
      for (final item in prepared) {
        final menuItemId = item['menu_item_id'] as String;
        final quantity = item['quantity'] as int;
        final updated = (item['stock_before'] as int) + quantity;
        if (updated < 0 || updated > 9000000000000000) {
          throw StateError('The resulting stock quantity is outside the supported range.');
        }
        final lineId = item['line_id'] as String;
        final movementKey = 'purchase:$purchaseId:$lineId';
        await txn.insert('purchase_items', {
          'id': lineId, 'purchase_id': purchaseId,
          'menu_item_id': menuItemId, 'sku_snapshot': item['sku'],
          'item_name_snapshot': item['name'], 'quantity_milli': quantity,
          'unit_cost_paise': item['unit_cost'],
          'line_total_paise': item['line_total'],
        });
        await txn.update('menu_items', {
          'stock_quantity_milli': updated, 'updated_at_utc_ms': now,
        }, where: 'id = ?', whereArgs: [menuItemId]);
        await txn.insert('stock_movements', {
          'id': _id(), 'menu_item_id': menuItemId,
          'movement_type': 'restock', 'quantity_delta_milli': quantity,
          'stock_after_milli': updated, 'idempotency_key': movementKey,
          'reason': 'Supplier purchase $invoice', 'actor_user_id': actor.user.id,
          'created_at_utc_ms': now,
        });
        await txn.insert('sync_queue', {
            'id': _id(), 'entity_type': 'stock_movement',
            'entity_id': movementKey, 'operation': 'upsert',
            'payload_json': jsonEncode({
              'sku': item['sku'], 'movement_type': 'restock',
              'quantity_delta_milli': quantity,
              'stock_after_milli': updated, 'idempotency_key': movementKey,
              'reason': 'Supplier purchase $invoice',
              'created_at_utc_ms': now,
            }),
            'idempotency_key': 'stock:$movementKey',
            'status': 'pending', 'attempt_count': 0,
            'created_at_utc_ms': now, 'updated_at_utc_ms': now,
        });
      }
      await txn.insert('audit_logs', {
        'id': _id(), 'actor_user_id': actor.user.id,
        'action': 'purchase_received', 'entity_type': 'purchase',
        'entity_id': purchaseId,
        'details_json': jsonEncode({
          'supplier_id': supplierId, 'invoice_number': invoice,
          'line_count': prepared.length, 'total_cost_paise': total,
        }),
        'created_at_utc_ms': now,
      });
      return purchaseId;
    });
  }

  Future<List<Map<String, Object?>>> getPurchases({
    required AuthSession actor, int limit = 100,
  }) async {
    if (limit < 1 || limit > 500) throw ArgumentError.value(limit, 'limit');
    await _authorizeRead(actor);
    final db = await _database.database;
    return db.rawQuery('''
      SELECT p.id, p.invoice_number, p.total_cost_paise,
        p.received_at_utc_ms, s.name AS supplier_name,
        COUNT(pi.id) AS line_count
      FROM purchases p
      JOIN suppliers s ON s.id = p.supplier_id
      LEFT JOIN purchase_items pi ON pi.purchase_id = p.id
      GROUP BY p.id
      ORDER BY p.received_at_utc_ms DESC
      LIMIT ?
    ''', [limit]);
  }

  Future<List<Map<String, Object?>>> getPurchaseItems(
    String purchaseId, {required AuthSession actor}
  ) async {
    await _authorizeRead(actor);
    final db = await _database.database;
    return db.query('purchase_items',
      where: 'purchase_id = ?', whereArgs: [purchaseId],
      orderBy: 'item_name_snapshot COLLATE NOCASE');
  }
}
