import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:kushigrand_pos/data/app_database.dart';

void main() {
  late AppDatabase appDatabase;
  late Database db;

  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  setUp(() async {
    appDatabase = AppDatabase(databasePath: inMemoryDatabasePath);
    db = await appDatabase.database;
  });

  tearDown(() async {
    await appDatabase.close();
  });

  test('creates durable cloud cursor and classifies cloud inbox events', () async {
    final cursor = await db.query('cloud_sync_cursors');
    expect(cursor, isEmpty);
    final columns = await db.rawQuery('PRAGMA table_info(sync_inbox)');
    expect(columns.map((row) => row['name']), contains('source_kind'));
  });

  test('creates durable entity version and conflict ledgers', () async {
    final versions = await db.rawQuery('PRAGMA table_info(sync_entity_versions)');
    expect(versions.map((row) => row['name']), containsAll([
      'entity_type', 'entity_id', 'local_version', 'remote_version', 'last_event_id',
    ]));
    final conflicts = await db.rawQuery('PRAGMA table_info(sync_entity_conflicts)');
    expect(conflicts.map((row) => row['name']), containsAll([
      'id', 'entity_type', 'entity_id', 'local_version', 'remote_version',
      'local_payload_json', 'remote_payload_json', 'status', 'resolution_note',
    ]));
    await db.insert('sync_entity_versions', {
      'entity_type': 'menu_item', 'entity_id': 'item-1',
      'local_version': 2, 'remote_version': 1, 'updated_at_utc_ms': 1,
    });
    expect(await db.query('sync_entity_versions'), hasLength(1));
  });

  test('creates all core POS tables and indexes', () async {
    final rows = await db.rawQuery(
      "SELECT name FROM sqlite_master WHERE type = 'table'",
    );
    final names = rows.map((row) => row['name'] as String).toSet();

    expect(names, containsAll([
      'restaurants',
      'devices',
      'users',
      'categories',
      'menu_items',
      'dining_tables',
      'dining_table_reservations',
      'orders',
      'order_items',
      'payments',
      'payment_refund_records',
      'split_bills',
      'split_bill_items',
      'receipt_prints',
      'kot_tickets',
      'kot_items',
      'sync_queue',
      'cloud_sync_cursors',
      'sync_entity_versions',
      'sync_entity_conflicts',
      'kiosk_settings',
      'kiosk_checkout_attempts',
      'kiosk_token_sequences',
      'kiosk_operational_events',
      'hotel_room_service_outbox',
      'audit_logs',
    ]));

    expect(await db.getVersion(), AppDatabase.schemaVersion);
    final menuColumns = await db.rawQuery('PRAGMA table_info(menu_items)');
    expect(menuColumns.map((row) => row['name']), contains('image_url'));
    final orderColumns = await db.rawQuery('PRAGMA table_info(orders)');
    expect(orderColumns.map((row) => row['name']), containsAll(['service_charge_paise', 'kiosk_token', 'kiosk_outlet_id', 'kiosk_business_day', 'source_channel', 'kiosk_payment_preference']));
    final kioskSettingsColumns = await db.rawQuery('PRAGMA table_info(kiosk_settings)');
    expect(kioskSettingsColumns.map((row) => row['name']), containsAll(['outlet_id', 'token_reset_hour', 'token_reset_minute', 'maintenance_mode', 'terminal_id']));
    final paymentColumns = await db.rawQuery('PRAGMA table_info(payments)');
    expect(paymentColumns.map((row) => row['name']), containsAll(['bill_id', 'provider_intent_id']));
    final splitBillColumns = await db.rawQuery('PRAGMA table_info(split_bills)');
    expect(splitBillColumns.map((row) => row['name']), contains('tax_adjustment_paise'));
    final reservationColumns = await db.rawQuery('PRAGMA table_info(dining_table_reservations)');
    expect(reservationColumns.map((row) => row['name']), contains('table_ids_json'));
  });

  test('upgrades v20 reservations with legacy table assignments intact', () async {
    final directory = await Directory.systemTemp.createTemp('kushigrand-v20-');
    final path = '${directory.path}/pos-v20.db';
    final legacyDb = await databaseFactory.openDatabase(
      path,
      options: OpenDatabaseOptions(
        version: 20,
        onCreate: (db, version) async {
          await db.execute('''CREATE TABLE dining_table_reservations (
            id TEXT PRIMARY KEY,
            table_id TEXT
          )''');
          await db.insert('dining_table_reservations', {
            'id': 'reservation-v20',
            'table_id': 'table-legacy',
          });
        },
      ),
    );
    await legacyDb.close();

    final upgraded = AppDatabase(databasePath: path);
    final upgradedDb = await upgraded.database;
    expect(await upgradedDb.getVersion(), AppDatabase.schemaVersion);
    final columns = await upgradedDb.rawQuery('PRAGMA table_info(dining_table_reservations)');
    expect(columns.map((row) => row['name']), contains('table_ids_json'));
    final reservation = (await upgradedDb.query(
      'dining_table_reservations',
      where: 'id = ?',
      whereArgs: ['reservation-v20'],
    )).single;
    expect(reservation['table_id'], 'table-legacy');
    expect(reservation['table_ids_json'], '["table-legacy"]');

    await upgraded.close();
    await directory.delete(recursive: true);
  });

  test('persists room-service outbox requests and retry state', () async {
    final now = DateTime.now().millisecondsSinceEpoch;
    await db.insert('hotel_room_service_outbox', {
      'idempotency_key': 'outbox-key-1', 'hotel_id': 'hotel-1',
      'restaurant_id': 'restaurant-1', 'reservation_id': 'reservation-1',
      'request_json': '{\"items\":[{\"menu_item_id\":\"item-1\",\"quantity\":1}],\"notes\":null}',
      'status': 'pending', 'attempt_count': 0,
      'created_at_utc_ms': now, 'updated_at_utc_ms': now,
    });
    await db.update('hotel_room_service_outbox', {
      'status': 'failed', 'attempt_count': 1, 'last_error': 'offline',
    }, where: 'idempotency_key = ?', whereArgs: ['outbox-key-1']);
    final saved = (await db.query('hotel_room_service_outbox',
      where: 'idempotency_key = ?', whereArgs: ['outbox-key-1'])).single;
    expect(saved['status'], 'failed');
    expect(saved['attempt_count'], 1);
    expect(saved['request_json'], contains('item-1'));
    await db.update('hotel_room_service_outbox', {
      'status': 'submitted', 'server_order_id': 'server-order-1', 'last_error': null,
    }, where: 'idempotency_key = ?', whereArgs: ['outbox-key-1']);
    expect((await db.query('hotel_room_service_outbox')).single['server_order_id'], 'server-order-1');
  });

  test('stores prices as integer paise and enforces unique payment keys', () async {
    final now = DateTime.now().millisecondsSinceEpoch;
    await db.insert('devices', {
      'id': 'device-1',
      'device_name': 'Master tablet',
      'device_role': 'master',
      'created_at_utc_ms': now,
    });

    await db.insert('orders', {
      'id': 'order-1',
      'order_number': 'KG-0001',
      'order_type': 'takeaway',
      'subtotal_paise': 12500,
      'discount_paise': 0,
      'tax_paise': 0,
      'total_paise': 12500,
      'idempotency_key': 'order-key-1',
      'device_id': 'device-1',
      'created_at_utc_ms': now,
      'updated_at_utc_ms': now,
    });

    final payment = {
      'id': 'payment-1',
      'order_id': 'order-1',
      'payment_method': 'upi',
      'amount_paise': 12500,
      'status': 'captured',
      'idempotency_key': 'payment-key-1',
      'device_id': 'device-1',
      'created_at_utc_ms': now,
    };
    await db.insert('payments', payment);

    await expectLater(
      db.insert('payments', {
        ...payment,
        'id': 'payment-2',
      }),
      throwsA(isA<DatabaseException>()),
    );
  });

  test('rolls back all writes when a transaction fails', () async {
    final now = DateTime.now().millisecondsSinceEpoch;

    await expectLater(
      db.transaction((txn) async {
        await txn.insert('devices', {
          'id': 'device-tx',
          'device_name': 'Temporary',
          'device_role': 'terminal',
          'created_at_utc_ms': now,
        });
        throw StateError('force rollback');
      }),
      throwsA(isA<StateError>()),
    );

    expect(
      await db.query('devices', where: 'id = ?', whereArgs: ['device-tx']),
      isEmpty,
    );
  });

  test('upgrades an existing v11 database to the current schema without losing restaurant data', () async {
    final directory = await Directory.systemTemp.createTemp('kushigrand-v11-');
    final path = '${directory.path}/pos-v11.db';
    final now = DateTime.now().millisecondsSinceEpoch;
    final legacyDb = await databaseFactory.openDatabase(
      path,
      options: OpenDatabaseOptions(
        version: 11,
        onCreate: (db, version) async {
          await db.execute('''CREATE TABLE restaurants (
            id TEXT PRIMARY KEY,
            name TEXT NOT NULL,
            currency_code TEXT NOT NULL,
            created_at_utc_ms INTEGER NOT NULL,
            updated_at_utc_ms INTEGER NOT NULL
          )''');
          await db.execute('CREATE TABLE orders (id TEXT PRIMARY KEY)');
          await db.execute('CREATE TABLE payments (id TEXT PRIMARY KEY)');
          await db.execute('CREATE TABLE menu_items (id TEXT PRIMARY KEY)');
          await db.execute('''CREATE TABLE ingredients (
            id TEXT PRIMARY KEY, name TEXT NOT NULL, unit_code TEXT NOT NULL,
            stock_quantity_milli INTEGER NOT NULL, low_stock_threshold_milli INTEGER NOT NULL,
            is_active INTEGER NOT NULL, created_at_utc_ms INTEGER NOT NULL,
            updated_at_utc_ms INTEGER NOT NULL
          )''');
          await db.execute('''CREATE TABLE recipe_components (
            id TEXT PRIMARY KEY, menu_item_id TEXT NOT NULL, ingredient_id TEXT NOT NULL,
            quantity_per_menu_unit_milli INTEGER NOT NULL
          )''');
          await db.execute('''CREATE TABLE ingredient_movements (
            id TEXT PRIMARY KEY, ingredient_id TEXT NOT NULL, movement_type TEXT NOT NULL,
            quantity_delta_milli INTEGER NOT NULL, stock_after_milli INTEGER NOT NULL,
            reference_id TEXT, idempotency_key TEXT NOT NULL UNIQUE, reason TEXT NOT NULL,
            actor_user_id TEXT, created_at_utc_ms INTEGER NOT NULL
          )''');
          await db.insert('orders', {'id': 'legacy-order-v11'});
          await db.insert('payments', {'id': 'legacy-payment-v11'});
          await db.insert('menu_items', {'id': 'legacy-menu-v11'});
          await db.insert('ingredients', {
            'id': 'legacy-ingredient-v11', 'name': 'Legacy Flour', 'unit_code': 'g',
            'stock_quantity_milli': 5000, 'low_stock_threshold_milli': 500,
            'is_active': 1, 'created_at_utc_ms': now, 'updated_at_utc_ms': now,
          });
          await db.insert('recipe_components', {
            'id': 'legacy-recipe-v11', 'menu_item_id': 'legacy-menu-v11',
            'ingredient_id': 'legacy-ingredient-v11',
            'quantity_per_menu_unit_milli': 250,
          });
          await db.insert('ingredient_movements', {
            'id': 'legacy-movement-v11', 'ingredient_id': 'legacy-ingredient-v11',
            'movement_type': 'opening', 'quantity_delta_milli': 5000,
            'stock_after_milli': 5000, 'reference_id': null,
            'idempotency_key': 'legacy-opening-v11', 'reason': 'Opening balance',
            'actor_user_id': null, 'created_at_utc_ms': now,
          });
          await db.insert('restaurants', {
            'id': 'restaurant-v11',
            'name': 'Existing Restaurant',
            'currency_code': 'INR',
            'created_at_utc_ms': now,
            'updated_at_utc_ms': now,
          });
        },
      ),
    );
    await legacyDb.close();

    final upgraded = AppDatabase(databasePath: path);
    final upgradedDb = await upgraded.database;
    expect(await upgradedDb.getVersion(), AppDatabase.schemaVersion);
    final preserved = await upgradedDb.query(
      'restaurants',
      where: 'id = ?',
      whereArgs: ['restaurant-v11'],
    );
    expect(preserved.single['name'], 'Existing Restaurant');
    expect(preserved.single['currency_code'], 'INR');
    expect(
      await upgradedDb.query('orders', where: 'id = ?', whereArgs: ['legacy-order-v11']),
      hasLength(1),
    );
    expect(
      await upgradedDb.query('payments', where: 'id = ?', whereArgs: ['legacy-payment-v11']),
      hasLength(1),
    );
    expect((await upgradedDb.query('ingredients',
      where: 'id = ?', whereArgs: ['legacy-ingredient-v11'])).single[
        'stock_quantity_milli'], 5000);
    expect(await upgradedDb.query('recipe_components',
      where: 'id = ?', whereArgs: ['legacy-recipe-v11']), hasLength(1));
    expect(await upgradedDb.query('ingredient_movements',
      where: 'id = ?', whereArgs: ['legacy-movement-v11']), hasLength(1));

    final orderColumns = await upgradedDb.rawQuery('PRAGMA table_info(orders)');
    expect(orderColumns.map((row) => row['name']),
        contains('service_charge_paise'));
    final paymentColumns = await upgradedDb.rawQuery('PRAGMA table_info(payments)');
    expect(paymentColumns.map((row) => row['name']), contains('bill_id'));
    final tables = await upgradedDb.rawQuery(
      "SELECT name FROM sqlite_master WHERE type = 'table'",
    );
    expect(tables.map((row) => row['name']), containsAll([
      'split_bills',
      'split_bill_items',
      'receipt_prints',
      'menu_modifier_groups',
      'menu_modifier_options',
      'menu_item_modifier_groups',
      'order_item_modifiers',
    ]));

    await upgraded.close();
    await directory.delete(recursive: true);
  });
  test('upgrades v25 modifier group index to allow duplicate names per item', () async {
    final directory = await Directory.systemTemp.createTemp('kushigrand-v25-');
    final path = '${directory.path}/pos-v25.db';
    final legacyDb = await databaseFactory.openDatabase(
      path,
      options: OpenDatabaseOptions(
        version: 25,
        onCreate: (db, version) async {
          await db.execute('''CREATE TABLE menu_modifier_groups (
            id TEXT PRIMARY KEY, name TEXT NOT NULL COLLATE NOCASE,
            modifier_type TEXT NOT NULL, selection_min INTEGER NOT NULL,
            selection_max INTEGER NOT NULL, is_active INTEGER NOT NULL,
            created_at_utc_ms INTEGER NOT NULL, updated_at_utc_ms INTEGER NOT NULL
          )''');
          await db.execute('''CREATE UNIQUE INDEX idx_modifier_groups_name_type
            ON menu_modifier_groups(name COLLATE NOCASE, modifier_type)''');
        },
      ),
    );
    await legacyDb.close();

    final upgraded = AppDatabase(databasePath: path);
    final upgradedDb = await upgraded.database;
    expect(await upgradedDb.getVersion(), AppDatabase.schemaVersion);
    final index = (await upgradedDb.rawQuery(
      "PRAGMA index_list('menu_modifier_groups')",
    )).singleWhere((row) => row['name'] == 'idx_modifier_groups_name_type');
    expect(index['unique'], 0);
    final now = DateTime.now().millisecondsSinceEpoch;
    for (final id in ['group-v25-a', 'group-v25-b']) {
      await upgradedDb.insert('menu_modifier_groups', {
        'id': id, 'name': 'Extras', 'modifier_type': 'addon',
        'selection_min': 0, 'selection_max': 5, 'is_active': 1,
        'created_at_utc_ms': now, 'updated_at_utc_ms': now,
      });
    }
    expect(await upgradedDb.query('menu_modifier_groups',
      where: 'name = ? AND modifier_type = ?', whereArgs: ['Extras', 'addon']),
      hasLength(2));
    await upgraded.close();
    await directory.delete(recursive: true);
  });

  test('PR2 schema upgrade preserves pending inbox rows and adds hotel mirror', () async {
    final directory = await Directory.systemTemp.createTemp('funtastik-v30-');
    final path = '${directory.path}/pos-v30.db';
    final legacy = await databaseFactory.openDatabase(path,
      options: OpenDatabaseOptions(version: 30, onCreate: (db, version) async {
        await db.execute('''CREATE TABLE sync_inbox (
          id TEXT PRIMARY KEY, source_device_id TEXT NOT NULL,
          source_kind TEXT NOT NULL DEFAULT 'cloud',
          entity_type TEXT NOT NULL, entity_id TEXT NOT NULL,
          operation TEXT NOT NULL, payload_json TEXT NOT NULL,
          idempotency_key TEXT NOT NULL UNIQUE,
          status TEXT NOT NULL DEFAULT 'received',
          received_at_utc_ms INTEGER NOT NULL,
          processed_at_utc_ms INTEGER, last_error TEXT
        )''');
        await db.insert('sync_inbox', {
          'id': 'pending-hotel-v30', 'source_device_id': 'source-v30',
          'source_kind': 'cloud', 'entity_type': 'hotel_guest',
          'entity_id': 'guest-v30', 'operation': 'upsert',
          'payload_json': '{"id":"guest-v30","hotel_id":"hotel-v30"}',
          'idempotency_key': 'source-v30:cloud:44',
          'status': 'received', 'received_at_utc_ms': 44,
        });
      }),
    );
    await legacy.close();
    final upgraded = AppDatabase(databasePath: path);
    final db = await upgraded.database;
    expect(await db.getVersion(), AppDatabase.schemaVersion);
    final columns = await db.rawQuery('PRAGMA table_info(sync_inbox)');
    expect(columns.map((row) => row['name']), contains('remote_version'));
    final pending = (await db.query('sync_inbox',
      where: 'id = ?', whereArgs: ['pending-hotel-v30'])).single;
    expect(pending['status'], 'received');
    expect(pending['entity_id'], 'guest-v30');
    expect(pending['remote_version'], isNull);
    expect(await db.query('hotel_sync_entities'), isEmpty);
    await upgraded.close();
    await directory.delete(recursive: true);
  });

}
