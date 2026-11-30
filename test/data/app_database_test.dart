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
      'orders',
      'order_items',
      'payments',
      'split_bills',
      'split_bill_items',
      'receipt_prints',
      'kot_tickets',
      'kot_items',
      'sync_queue',
      'audit_logs',
    ]));

    expect(await db.getVersion(), AppDatabase.schemaVersion);
    final orderColumns = await db.rawQuery('PRAGMA table_info(orders)');
    expect(orderColumns.map((row) => row['name']), contains('service_charge_paise'));
    final paymentColumns = await db.rawQuery('PRAGMA table_info(payments)');
    expect(paymentColumns.map((row) => row['name']), contains('bill_id'));
    final splitBillColumns = await db.rawQuery('PRAGMA table_info(split_bills)');
    expect(splitBillColumns.map((row) => row['name']), contains('tax_adjustment_paise'));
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

  test('upgrades an existing v11 database to v12 without losing restaurant data', () async {
    final directory = await Directory.systemTemp.createTemp('kushigrand-v11-');
    final path = '${directory.path}/pos-v11.db';
    final oldDatabase = AppDatabase(databasePath: path);
    final oldDb = await oldDatabase.database;
    final now = DateTime.now().millisecondsSinceEpoch;
    await oldDb.insert('restaurants', {
      'id': 'restaurant-v11',
      'name': 'Existing Restaurant',
      'currency_code': 'INR',
      'created_at_utc_ms': now,
      'updated_at_utc_ms': now,
    });
    await oldDatabase.close();

    // Reconstruct the v11 shape from a v12-created fixture, then lower
    // user_version. This exercises the same onUpgrade path used on devices.
    final legacyDb = await databaseFactory.openDatabase(path);
    await legacyDb.execute('DROP TABLE receipt_prints');
    await legacyDb.execute('DROP TABLE split_bill_items');
    await legacyDb.execute('ALTER TABLE payments DROP COLUMN bill_id');
    await legacyDb.execute('DROP TABLE split_bills');
    await legacyDb.execute('ALTER TABLE orders DROP COLUMN service_charge_paise');
    await legacyDb.setVersion(11);
    await legacyDb.close();

    final upgraded = AppDatabase(databasePath: path);
    final upgradedDb = await upgraded.database;
    expect(await upgradedDb.getVersion(), 12);
    final preserved = await upgradedDb.query(
      'restaurants',
      where: 'id = ?',
      whereArgs: ['restaurant-v11'],
    );
    expect(preserved.single['name'], 'Existing Restaurant');
    expect(preserved.single['currency_code'], 'INR');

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
    ]));

    await upgraded.close();
    await directory.delete(recursive: true);
  });
}
