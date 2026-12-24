import 'dart:convert';
import 'dart:math';

import 'package:sqflite/sqflite.dart';

import 'app_database.dart';
import 'auth_repository.dart';

class RestaurantProfileRepository {
  RestaurantProfileRepository(this._database);
  final AppDatabase _database;

  static String _newId() {
    final random = Random.secure();
    return List.generate(32, (_) => random.nextInt(16).toRadixString(16)).join();
  }

  static const businessTypes = <String, String>{
    'full_service': 'Full-service restaurant',
    'quick_service': 'Quick-service restaurant',
    'cafe': 'Cafe',
    'bakery_sweets': 'Bakery and sweets shop',
    'cloud_kitchen': 'Cloud kitchen',
    'catering': 'Catering',
    'other': 'Other',
  };

  static const gstTreatments = <String, String>{
    'not_registered': 'Not registered for GST',
    'restaurant_5': 'Restaurant service – 5% GST',
    'specified_premises_18': 'Specified premises – 18% GST',
    'exempt': 'Exempt supply',
  };

  static const orderTypes = <String, String>{
    'dine_in': 'Dine-in',
    'pickup': 'Pickup / takeaway',
    'delivery': 'Delivery',
  };

  static const modules = <String, String>{
    'billing': 'Billing',
    'menu': 'Menu management',
    'orders': 'Order management',
    'kitchen': 'Kitchen / KOT',
    'tables': 'Table management',
    'inventory': 'Inventory',
    'reports': 'Reports',
  };

  Future<void> _authorize(Transaction txn, AuthSession actor) async {
    final users = await txn.query(
      'users',
      columns: ['role', 'is_active'],
      where: 'id = ?',
      whereArgs: [actor.user.id],
      limit: 1,
    );
    if (users.isEmpty || users.single['is_active'] != 1) {
      throw const AuthException('Your account is inactive or no longer exists. Sign in again.');
    }
    if (users.single['role'] == 'owner') return;
    final grants = await txn.query(
      'user_permissions',
      columns: ['granted'],
      where: 'user_id = ? AND permission = ?',
      whereArgs: [actor.user.id, PosPermission.managePricesAndTax.name],
      limit: 1,
    );
    if (grants.isEmpty || grants.single['granted'] != 1) {
      throw const AuthException('Permission denied: managePricesAndTax.');
    }
  }

  Future<Map<String, Object?>> getProfile({required AuthSession actor}) async {
    final db = await _database.database;
    return db.transaction((txn) async {
      await _authorize(txn, actor);
      final rows = await txn.query('restaurant_profile', where: "id = 'default'", limit: 1);
      if (rows.isEmpty) {
      return {
        'id': 'default',
        'restaurant_name': 'KushiGrand',
        'business_type': 'full_service',
        'currency_code': 'INR',
        'tax_mode': 'exclusive',
        'gstin': null,
        'gst_treatment': 'not_registered',
        'gst_supply_type': 'intra_state',
        'enabled_order_types_json': jsonEncode(orderTypes.keys.toList()),
        'enabled_modules_json': jsonEncode(modules.keys.toList()),
      };
    }
      return rows.single;
    });
  }

  Future<void> saveProfile({
    required AuthSession actor,
    required String restaurantName,
    required String businessType,
    required String taxMode,
    required String? gstin,
    required String gstTreatment,
    required String gstSupplyType,
    required Set<String> enabledOrderTypes,
    required Set<String> enabledModules,
  }) async {
    final name = restaurantName.trim();
    if (name.isEmpty) throw ArgumentError('Restaurant name is required.');
    if (!businessTypes.containsKey(businessType)) throw ArgumentError('Choose a valid restaurant type.');
    if (!['inclusive', 'exclusive'].contains(taxMode)) throw ArgumentError('Choose a valid tax mode.');
    if (!gstTreatments.containsKey(gstTreatment)) throw ArgumentError('Choose a valid GST treatment.');
    if (!['intra_state', 'inter_state'].contains(gstSupplyType)) throw ArgumentError('Choose a valid place-of-supply type.');
    if (gstTreatment != 'not_registered' && gstTreatment != 'exempt' && (gstin == null || gstin.trim().isEmpty)) {
      throw ArgumentError('Enter the restaurant GSTIN before enabling a taxable GST treatment.');
    }
    if (enabledOrderTypes.isEmpty) throw ArgumentError('Enable at least one order type.');
    if (!enabledModules.contains('billing') || !enabledModules.contains('orders')) {
      throw ArgumentError('Billing and order management are required core modules.');
    }
    if (!enabledOrderTypes.every(orderTypes.containsKey) ||
        !enabledModules.every(modules.containsKey)) {
      throw ArgumentError('The configuration contains an unsupported option.');
    }

    final db = await _database.database;
    final now = DateTime.now().toUtc().millisecondsSinceEpoch;
    await db.transaction((txn) async {
      await _authorize(txn, actor);
      final existing = await txn.query('restaurant_profile',
        columns: ['restaurant_id', 'created_at_utc_ms', 'phone', 'email', 'address'],
        where: "id = 'default'", limit: 1);
      final restaurantId = actor.restaurantId ??
          (existing.isNotEmpty ? existing.single['restaurant_id'] as String? : null);
      final createdAt = existing.isNotEmpty
          ? existing.single['created_at_utc_ms'] as int : now;
      final orderTypesJson = jsonEncode(orderTypes.keys.where(enabledOrderTypes.contains).toList());
      final modulesJson = jsonEncode(modules.keys.where(enabledModules.contains).toList());
      await txn.insert('restaurant_profile', {
        'id': 'default', 'restaurant_id': restaurantId,
        'restaurant_name': name, 'business_type': businessType,
        'phone': existing.isNotEmpty ? existing.single['phone'] : null,
        'email': existing.isNotEmpty ? existing.single['email'] : null,
        'address': existing.isNotEmpty ? existing.single['address'] : null,
        'currency_code': 'INR', 'tax_mode': taxMode,
        'gst_treatment': gstTreatment, 'gst_supply_type': gstSupplyType,
        'gstin': gstin?.trim().isEmpty == true ? null : gstin?.trim(),
        'enabled_order_types_json': orderTypesJson,
        'enabled_modules_json': modulesJson,
        'created_at_utc_ms': createdAt, 'updated_at_utc_ms': now,
      }, conflictAlgorithm: ConflictAlgorithm.replace);
      if (restaurantId != null) {
        if (!RegExp(r'^[0-9a-fA-F-]{36}$').hasMatch(restaurantId)) {
          throw StateError('The active restaurant workspace has an invalid cloud tenant ID.');
        }
        await txn.update('restaurants', {'name': name, 'updated_at_utc_ms': now},
          where: 'id = ?', whereArgs: [restaurantId]);
        final payload = <String, Object?>{
          'id': restaurantId, 'restaurant_id': restaurantId,
          'display_name': name, 'business_type': businessType,
          'phone': existing.isNotEmpty ? existing.single['phone'] : null,
          'email': existing.isNotEmpty ? existing.single['email'] : null,
          'address': existing.isNotEmpty ? existing.single['address'] : null,
          'currency_code': 'INR', 'tax_mode': taxMode,
          'gstin': gstin?.trim().isEmpty == true ? null : gstin?.trim(),
          'gst_treatment': gstTreatment, 'gst_supply_type': gstSupplyType,
          'enabled_order_types': orderTypes.keys.where(enabledOrderTypes.contains).toList(),
          'enabled_modules': modules.keys.where(enabledModules.contains).toList(),
          'updated_at_utc_ms': now,
        };
        await txn.insert('sync_queue', {
          'id': _newId(), 'entity_type': 'restaurant_profile',
          'entity_id': restaurantId, 'operation': 'upsert',
          'payload_json': jsonEncode(payload),
          'idempotency_key': 'restaurant-profile:$restaurantId:$now:${_newId()}',
          'status': 'pending', 'attempt_count': 0,
          'created_at_utc_ms': now, 'updated_at_utc_ms': now,
        });
      }
    });
  }
}
).hasMatch(restaurantId)) {
          throw StateError('The active restaurant workspace has an invalid cloud tenant ID.');
        }
        await txn.update('restaurants', {'name': name, 'updated_at_utc_ms': now},
          where: 'id = ?', whereArgs: [restaurantId]);
        final payload = <String, Object?>{
          'id': restaurantId, 'restaurant_id': restaurantId,
          'display_name': name, 'business_type': businessType,
          'phone': existing.isNotEmpty ? existing.single['phone'] : null,
          'email': existing.isNotEmpty ? existing.single['email'] : null,
          'address': existing.isNotEmpty ? existing.single['address'] : null,
          'currency_code': 'INR', 'tax_mode': taxMode,
          'gstin': gstin?.trim().isEmpty == true ? null : gstin?.trim(),
          'gst_treatment': gstTreatment, 'gst_supply_type': gstSupplyType,
          'enabled_order_types': orderTypes.keys.where(enabledOrderTypes.contains).toList(),
          'enabled_modules': modules.keys.where(enabledModules.contains).toList(),
          'updated_at_utc_ms': now,
        };
        await txn.insert('sync_queue', {
          'id': _newId(), 'entity_type': 'restaurant_profile',
          'entity_id': restaurantId, 'operation': 'upsert',
          'payload_json': jsonEncode(payload),
          'idempotency_key': 'restaurant-profile:$restaurantId:$now:${_newId()}',
          'status': 'pending', 'attempt_count': 0,
          'created_at_utc_ms': now, 'updated_at_utc_ms': now,
        });
      }
    });
  }
}
