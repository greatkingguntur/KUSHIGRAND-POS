import 'dart:convert';

import 'package:sqflite/sqflite.dart';

import 'app_database.dart';

class RestaurantProfileRepository {
  RestaurantProfileRepository(this._database);
  final AppDatabase _database;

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

  Future<Map<String, Object?>> getProfile() async {
    final db = await _database.database;
    final rows = await db.query('restaurant_profile', where: "id = 'default'", limit: 1);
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
  }

  Future<void> saveProfile({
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
    await db.insert('restaurant_profile', {
      'id': 'default',
      'restaurant_name': name,
      'business_type': businessType,
      'currency_code': 'INR',
      'tax_mode': taxMode,
      'gst_treatment': gstTreatment,
      'gst_supply_type': gstSupplyType,
      'gstin': gstin?.trim().isEmpty == true ? null : gstin?.trim(),
      'enabled_order_types_json': jsonEncode(orderTypes.keys.where(enabledOrderTypes.contains).toList()),
      'enabled_modules_json': jsonEncode(modules.keys.where(enabledModules.contains).toList()),
      'created_at_utc_ms': now,
      'updated_at_utc_ms': now,
    }, conflictAlgorithm: ConflictAlgorithm.replace);
  }
}
