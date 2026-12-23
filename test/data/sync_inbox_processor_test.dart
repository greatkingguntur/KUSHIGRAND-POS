import 'dart:convert';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:kushigrand_pos/data/app_database.dart';
import 'package:kushigrand_pos/data/auth_repository.dart';
import 'package:kushigrand_pos/data/device_repository.dart';
import 'package:kushigrand_pos/data/ingredient_repository.dart';
import 'package:kushigrand_pos/data/menu_repository.dart';
import 'package:kushigrand_pos/data/stock_repository.dart';
import 'package:kushigrand_pos/data/sync_inbox_processor.dart';
import 'package:kushigrand_pos/data/sync_inbox_repository.dart';

void main() {
  late AppDatabase database;
  late SyncInboxRepository inbox;
  late SyncInboxProcessor processor;
  late String deviceId;
  late String pairingToken;
  late AuthSession owner;

  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  setUp(() async {
    database = AppDatabase(databasePath: inMemoryDatabasePath);
    await database.database;
    final auth = AuthRepository(database);
    await auth.bootstrapOwner(displayName: 'Owner', pin: '1234');
    owner = await auth.signIn(displayName: 'Owner', pin: '1234');
    final terminal = await DeviceRepository(database).registerTerminal(
      actor: owner, deviceName: 'Kitchen terminal');
    deviceId = terminal.deviceId;
    pairingToken = terminal.pairingToken;
    inbox = SyncInboxRepository(database);
    processor = SyncInboxProcessor(database);
  });

  tearDown(() async => database.close());

  Future<void> receive({
    required String type,
    required String id,
    required String key,
    required Map<String, Object?> payload,
    int receivedAt = 1000,
  }) async {
    await inbox.receive(
      sourceDeviceId: deviceId,
      pairingToken: pairingToken,
      entityType: type,
      entityId: id,
      operation: 'upsert',
      idempotencyKey: key,
      payload: payload,
      receivedAtUtcMs: receivedAt,
    );
  }

  Future<void> syncOrder() async {
    await receive(
      type: 'order',
      id: 'order-1',
      key: 'order:terminal:1',
      payload: {
        'id': 'order-1',
        'order_number': 'T-1',
        'order_type': 'takeaway',
        'subtotal_paise': 1000,
        'tax_paise': 0,
        'total_paise': 1000,
        'created_at_utc_ms': 1000,
        'items': [
          {
            'id': 'item-1',
            'sku_snapshot': 'TEA-001',
            'item_name_snapshot': 'Tea',
            'quantity_milli': 1000,
            'unit_price_paise': 1000,
            'tax_rate_basis_points': 0,
            'discount_paise': 0,
            'line_total_paise': 1000,
            'created_at_utc_ms': 1000,
          },
        ],
      },
    );
    final result = await processor.processReceived();
    expect(result.processed, 1);
    expect(result.rejected, 0);
  }



  test('applies cloud-issued kiosk tokens to the matching local order for Kitchen POS', () async {
    await syncOrder();
    const source = 'eeeeeeee-eeee-4eee-8eee-eeeeeeeeeeee';
    await inbox.receiveCloud(
      sourceDeviceId: source,
      sequenceId: 1,
      entityType: 'kiosk_order_token',
      entityId: 'order-1',
      operation: 'upsert',
      payload: {
        'id': 'order-1',
        'order_id': 'order-1',
        'kiosk_token': 17,
        'outlet_id': 'main-outlet',
        'business_day': '2026-12-13',
        'updated_at_utc_ms': 2000,
      },
    );

    final result = await processor.processReceived();
    expect(result.processed, 1);
    expect(result.rejected, 0);
    final order = (await (await database.database).query(
      'orders', where: 'id = ?', whereArgs: ['order-1'],
    )).single;
    expect(order['source_channel'], 'kiosk');
    expect(order['kiosk_token'], 17);
    expect(order['kiosk_outlet_id'], 'main-outlet');
    expect(order['kiosk_business_day'], '2026-12-13');
  });

  test('records unsupported cloud command events as rejected instead of blocking feed progress', () async {
    const source = 'dddddddd-dddd-4ddd-8ddd-dddddddddddd';
    await inbox.receiveCloud(
      sourceDeviceId: source,
      sequenceId: 1,
      entityType: 'order',
      entityId: 'unsupported-command',
      operation: 'command',
      payload: {'id': 'unsupported-command'},
    );

    final result = await processor.processReceived();
    expect(result.processed, 0);
    expect(result.rejected, 1);
    final rows = await (await database.database).query('sync_inbox',
      where: 'idempotency_key = ?', whereArgs: ['$source:cloud:1']);
    expect(rows.single['status'], 'rejected');
  });

  test('initial cloud menu fills gaps once without overwriting local edits', () async {
    Future<int> download(int price) => processor.fillMissingMenu(
      restaurantId: 'restaurant-a',
      categories: [
        {'id': 'remote-category', 'restaurant_id': 'restaurant-a',
         'sync_source_id': 'category-1', 'name': 'Hot drinks'},
      ],
      items: [
        {'id': 'item-1', 'restaurant_id': 'restaurant-a',
         'category_id': 'remote-category', 'name': 'Tea', 'price_paise': price},
      ],
    );
    expect(await download(1000), 2);
    expect(await download(2000), 0);
    final db = await database.database;
    final item = (await db.query('menu_items', where: 'id = ?', whereArgs: ['item-1'])).single;
    expect(item['category_id'], 'category-1');
    expect(item['price_paise'], 1000);
    expect(await db.query('sync_queue', where: 'entity_id = ?', whereArgs: ['item-1']), isEmpty);
  });

  test('initial menu refuses a mixed restaurant snapshot before writing', () async {
    await expectLater(processor.fillMissingMenu(
      restaurantId: 'restaurant-a',
      categories: [
        {'id': 'remote-category', 'restaurant_id': 'restaurant-a', 'name': 'Tea'},
      ],
      items: [
        {'id': 'other-item', 'restaurant_id': 'restaurant-b'},
      ],
    ), throwsFormatException);
    final db = await database.database;
    expect(await db.query('categories', where: 'id = ?', whereArgs: ['remote-category']), isEmpty);
  });

  test('applies cloud menu categories and items with stable IDs', () async {
    const categoryId = '11111111111141118111111111111111';
    const itemId = '22222222222242228222222222222222';
    await receive(
      type: 'menu_category', id: categoryId, key: 'menu-category:cloud:1',
      payload: {'id': categoryId, 'name': 'Hot Drinks', 'sort_order': 2, 'is_active': true},
      receivedAt: 1000,
    );
    await receive(
      type: 'menu_item', id: itemId, key: 'menu-item:cloud:2',
      payload: {
        'id': itemId, 'category_id': categoryId, 'name': 'Masala Tea',
        'description': 'Tea with spices', 'sku': 'TEA-PR4', 'price_paise': 15000,
        'tax_rate_basis_points': 500, 'is_vegetarian': true,
        'is_available': true, 'sort_order': 3, 'needs_review': false,
      },
      receivedAt: 1001,
    );

    final result = await processor.processReceived();
    expect(result.processed, 2);
    expect(result.rejected, 0);
    final db = await database.database;
    expect((await db.query('categories', where: 'id = ?', whereArgs: [categoryId])).single['name'], 'Hot Drinks');
    final item = (await db.query('menu_items', where: 'id = ?', whereArgs: [itemId])).single;
    expect(item['category_id'], categoryId);
    expect(item['price_paise'], 15000);
    expect(item['tax_rate_basis_points'], 500);
    expect(item['is_vegetarian'], 1);
  });

  test('queues Android menu category and item writes for cloud sync', () async {
    final menu = MenuRepository(database);
    final categoryId = await menu.saveCategory(actor: owner, name: 'Desserts', sortOrder: 4);
    final itemId = await menu.saveMenuItem(
      actor: owner, categoryId: categoryId, name: 'Gulab Jamun',
      sku: 'DESSERT-01', pricePaise: 25000, taxRateBasisPoints: 500,
      isVegetarian: true,
    );
    final db = await database.database;
    final queued = await db.query('sync_queue', orderBy: 'created_at_utc_ms, id');
    expect(queued.map((row) => row['entity_type']), containsAll(['menu_category', 'menu_item']));
    final itemEvent = queued.firstWhere((row) => row['entity_type'] == 'menu_item');
    final payload = jsonDecode(itemEvent['payload_json'] as String) as Map<String, dynamic>;
    expect(payload['id'], itemId);
    expect(payload['category_id'], categoryId);
    expect(payload['tax_rate_basis_points'], 500);
    expect(categoryId, hasLength(32));
    expect(itemId, hasLength(32));
  });

  test('applies safe cloud delete events as catalogue tombstones', () async {
    final db = await database.database;
    await db.insert('dining_tables', {
      'id': 'table-delete-1', 'name': 'Table Delete', 'capacity': 4,
      'is_active': 1, 'sort_order': 0,
    });
    const source = 'eeeeeeee-eeee-4eee-8eee-eeeeeeeeeeee';
    await inbox.receiveCloud(
      sourceDeviceId: source,
      sequenceId: 31,
      entityType: 'dining_table',
      entityId: 'table-delete-1',
      operation: 'delete',
      payload: {'id': 'table-delete-1'},
    );

    final result = await processor.processReceived();
    expect(result.processed, 1);
    expect(result.rejected, 0);
    expect((await db.query('dining_tables',
      where: 'id = ?', whereArgs: ['table-delete-1']))
      .single['is_active'], 0);
  });

  test('does not physically delete financial or historical records', () async {
    const source = 'ffffffff-ffff-4fff-8fff-ffffffffffff';
    await inbox.receiveCloud(
      sourceDeviceId: source,
      sequenceId: 32,
      entityType: 'order',
      entityId: 'order-protected',
      operation: 'delete',
      payload: {'id': 'order-protected'},
    );
    final result = await processor.processReceived();
    expect(result.processed, 0);
    expect(result.rejected, 1);
    final rows = await (await database.database).query('sync_inbox',
      where: 'idempotency_key = ?', whereArgs: ['$source:cloud:32']);
    expect(rows.single['status'], 'rejected');
    expect(rows.single['last_error'], contains('business lifecycle action'));
  });

  test('applies cloud kitchen updates from a different terminal to a shared order', () async {
    await syncOrder();
    await inbox.receiveCloud(
      sourceDeviceId: 'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb',
      sequenceId: 1,
      entityType: 'kot_ticket',
      entityId: 'remote-ticket-1',
      operation: 'upsert',
      payload: {
        'id': 'remote-ticket-1',
        'order_id': 'order-1',
        'station_id': 'default-kitchen',
        'status': 'preparing',
        'updated_at_utc_ms': 2000,
      },
      receivedAtUtcMs: 2000,
    );
    final result = await processor.processReceived();
    expect(result.processed, 1);
    expect(result.rejected, 0);
    final db = await database.database;
    expect((await db.query('kot_tickets', where: 'order_id = ?',
      whereArgs: ['order-1'])).single['status'], 'preparing');
  });

  test('syncs terminal sale stock deduction and exact cancellation restoration', () async {
    final itemId = await MenuRepository(database).saveMenuItem(
      actor: owner, name: 'Tea', sku: 'TEA-001', pricePaise: 1000,
      taxRateBasisPoints: 0, isVegetarian: true);
    await StockRepository(database).enableTracking(
      actor: owner, menuItemId: itemId, openingQuantityMilli: 10000,
      lowStockThresholdMilli: 1000, idempotencyKey: 'master-opening-sale-test');

    await syncOrder();
    const saleKey = 'sale:order-1:terminal-menu-item';
    await receive(
      type: 'stock_movement',
      id: saleKey,
      key: 'stock:$saleKey',
      payload: {
        'sku': 'TEA-001',
        'movement_type': 'sale',
        'quantity_delta_milli': -1000,
        'reference_id': 'order-1',
        'idempotency_key': saleKey,
        'reason': 'Order T-1',
        'created_at_utc_ms': 2001,
      },
      receivedAt: 2001,
    );
    final sale = await processor.processReceived();
    expect(sale.processed, 1);
    expect(sale.rejected, 0);

    var db = await database.database;
    expect((await db.query('menu_items',
      where: 'id = ?', whereArgs: [itemId])).single['stock_quantity_milli'], 9000);

    const overSaleKey = 'sale:order-1:another-local-item';
    await receive(
      type: 'stock_movement',
      id: overSaleKey,
      key: 'stock:$overSaleKey',
      payload: {
        'sku': 'TEA-001',
        'movement_type': 'sale',
        'quantity_delta_milli': -1000,
        'reference_id': 'order-1',
        'idempotency_key': overSaleKey,
        'reason': 'Excess sale',
        'created_at_utc_ms': 2002,
      },
      receivedAt: 2002,
    );
    final overSale = await processor.processReceived();
    expect(overSale.processed, 0);
    expect(overSale.rejected, 1);
    expect((await db.query('menu_items',
      where: 'id = ?', whereArgs: [itemId])).single['stock_quantity_milli'], 9000);

    await receive(
      type: 'order',
      id: 'order-1',
      key: 'order:order-1:cancelled-for-stock-test',
      payload: {
        'id': 'order-1',
        'status': 'cancelled',
        'updated_at_utc_ms': 3000,
      },
      receivedAt: 3000,
    );
    final cancelled = await processor.processReceived();
    expect(cancelled.processed, 1);
    expect(cancelled.rejected, 0);

    const voidKey = 'sale-void:order-1:terminal-menu-item';
    await receive(
      type: 'stock_movement',
      id: voidKey,
      key: 'stock:$voidKey',
      payload: {
        'sku': 'TEA-001',
        'movement_type': 'sale_void',
        'quantity_delta_milli': 1000,
        'reference_id': 'order-1',
        'idempotency_key': voidKey,
        'reason': 'Cancelled order order-1',
        'created_at_utc_ms': 3001,
      },
      receivedAt: 3001,
    );
    final restored = await processor.processReceived();
    expect(restored.processed, 1);
    expect(restored.rejected, 0);
    expect((await db.query('menu_items',
      where: 'id = ?', whereArgs: [itemId])).single['stock_quantity_milli'], 10000);
    expect(await db.query('stock_movements',
      where: "movement_type IN ('sale', 'sale_void')"), hasLength(2));
  });

  test('defers refund and payment events received before their source order', () async {
    await receive(
      type: 'refund',
      id: 'refund-out-of-order',
      key: 'refund:out-of-order',
      payload: {
        'id': 'refund-out-of-order',
        'payment_id': 'payment-out-of-order',
        'order_id': 'order-out-of-order',
        'amount_paise': 1000,
        'reason': 'Customer request',
        'created_at_utc_ms': 3000,
      },
      receivedAt: 1000,
    );
    await receive(
      type: 'payment',
      id: 'payment-out-of-order',
      key: 'payment:out-of-order',
      payload: {
        'id': 'payment-out-of-order',
        'order_id': 'order-out-of-order',
        'method': 'cash',
        'amount_paise': 1000,
        'reference_number': null,
        'created_at_utc_ms': 2000,
      },
      receivedAt: 2000,
    );
    await receive(
      type: 'order',
      id: 'order-out-of-order',
      key: 'order:out-of-order',
      payload: {
        'id': 'order-out-of-order',
        'order_number': 'T-OUT-OF-ORDER',
        'order_type': 'takeaway',
        'subtotal_paise': 1000,
        'tax_paise': 0,
        'total_paise': 1000,
        'created_at_utc_ms': 1000,
        'items': [
          {
            'id': 'item-out-of-order',
            'item_name_snapshot': 'Tea',
            'quantity_milli': 1000,
            'unit_price_paise': 1000,
            'tax_rate_basis_points': 0,
            'discount_paise': 0,
            'line_total_paise': 1000,
            'created_at_utc_ms': 1000,
          },
        ],
      },
      receivedAt: 3000,
    );

    final result = await processor.processReceived();
    expect(result.processed, 3);
    expect(result.rejected, 0);

    final db = await database.database;
    expect((await db.query('orders',
      where: 'id = ?', whereArgs: ['order-out-of-order']))
        .single['payment_status'], 'refunded');
    expect(await db.query('payments',
      where: 'id = ?', whereArgs: ['payment-out-of-order']), hasLength(1));
    expect(await db.query('refunds',
      where: 'id = ?', whereArgs: ['refund-out-of-order']), hasLength(1));
    for (final key in [
      'refund:out-of-order',
      'payment:out-of-order',
      'order:out-of-order',
    ]) {
      expect((await inbox.getEventStatus(
        sourceDeviceId: deviceId, idempotencyKey: key))?['status'], 'processed');
    }
  });

  test('Web payment precedes completion without granting LAN access', () async {
    await syncOrder();
    final db = await database.database;
    final changes = [
      {'id': 'order-1', 'status': 'served', 'updated_at_utc_ms': 3000},
      {
        'id': 'web-payment', 'order_id': 'order-1', 'method': 'upi',
        'amount_paise': 1000, 'checkout_total_paise': 1000,
        'created_at_utc_ms': 4000,
      },
      {'id': 'order-1', 'status': 'completed', 'updated_at_utc_ms': 5000},
    ];
    for (var i = 0; i < changes.length; i++) {
      final receipt = await inbox.receiveCloud(
        sourceDeviceId: 'web-source',
        sequenceId: i + 1,
        entityType: i == 1 ? 'payment' : 'order',
        entityId: changes[i]['id'] as String,
        operation: 'upsert',
        payload: changes[i],
        receivedAtUtcMs: 6000,
      );
      // Deliberately reverse lexical receipt order.
      await db.update('sync_inbox', {'id': 'receipt-${3 - i}'},
          where: 'id = ?', whereArgs: [receipt.id]);
    }
    final result = await processor.processReceived();
    expect(result.rejected, 0);
    expect(result.processed, 3);
    expect((await db.query('orders')).single['status'], 'completed');
    expect((await db.query('payments')).single['device_id'], 'web-source');
    final source = (await db.query('devices',
        where: 'id = ?', whereArgs: ['web-source'])).single;
    expect(source['is_active'], 0);
    expect(source['pairing_token_hash'], isNull);
  });

  test('rejects a Web capture against a different checkout total', () async {
    await syncOrder();
    await receive(
      type: 'payment',
      id: 'web-payment-1',
      key: 'payment:web-payment-1',
      payload: {
        'id': 'web-payment-1',
        'order_id': 'order-1',
        'method': 'upi',
        'amount_paise': 100,
        'checkout_total_paise': 101,
        'created_at_utc_ms': 2000,
      },
      receivedAt: 2000,
    );
    expect((await processor.processReceived()).rejected, 1);
    final db = await database.database;
    expect(await db.query('payments'), isEmpty);
  });

  test('preserves Razorpay provider when a terminal payment syncs to Master', () async {
    await syncOrder();
    await receive(
      type: 'payment',
      id: 'razorpay-payment-1',
      key: 'payment:razorpay-payment-1',
      payload: {
        'id': 'razorpay-payment-1',
        'order_id': 'order-1',
        'method': 'other',
        'provider': 'razorpay',
        'amount_paise': 1000,
        'reference_number': 'pay_test_123',
        'created_at_utc_ms': 2000,
      },
      receivedAt: 2000,
    );

    final result = await processor.processReceived();
    expect(result.processed, 1);
    expect(result.rejected, 0);
    final db = await database.database;
    final payment = (await db.query('payments',
      where: 'id = ?', whereArgs: ['razorpay-payment-1'])).single;
    expect(payment['payment_method'], 'other');
    expect(payment['payment_provider'], 'razorpay');
    final audit = (await db.query('audit_logs',
      where: 'entity_id = ?', whereArgs: ['razorpay-payment-1'])).single;
    expect(audit['details_json'], contains('"provider":"razorpay"'));
  });

  test('rejects Razorpay provider paired with a manual tender method', () async {
    await syncOrder();
    await receive(
      type: 'payment',
      id: 'invalid-provider-payment',
      key: 'payment:invalid-provider-payment',
      payload: {
        'id': 'invalid-provider-payment',
        'order_id': 'order-1',
        'method': 'cash',
        'provider': 'razorpay',
        'amount_paise': 1000,
        'reference_number': null,
        'created_at_utc_ms': 2000,
      },
      receivedAt: 2000,
    );

    final result = await processor.processReceived();
    expect(result.processed, 0);
    expect(result.rejected, 1);
    expect(await (await database.database).query('payments',
      where: 'id = ?', whereArgs: ['invalid-provider-payment']), isEmpty);
  });

  test('syncs full refunds idempotently and marks order refunded only after all payments', () async {
    await syncOrder();

    for (final id in ['terminal-payment-1', 'terminal-payment-2']) {
      await receive(
        type: 'payment',
        id: id,
        key: 'payment:$id',
        payload: {
          'id': id,
          'order_id': 'order-1',
          'method': 'cash',
          'amount_paise': 500,
          'reference_number': null,
          'created_at_utc_ms': 2000,
        },
        receivedAt: 2000,
      );
      final payment = await processor.processReceived();
      expect(payment.processed, 1);
      expect(payment.rejected, 0);
    }

    Map<String, Object?> refund(String id, String paymentId, {String reason = 'Customer request'}) => {
      'id': id,
      'payment_id': paymentId,
      'order_id': 'order-1',
      'amount_paise': 500,
      'reason': reason,
      'created_at_utc_ms': 3000,
    };

    await receive(
      type: 'refund',
      id: 'refund-1',
      key: 'refund:refund-1',
      payload: refund('refund-1', 'terminal-payment-1'),
      receivedAt: 3000,
    );
    final firstRefund = await processor.processReceived();
    expect(firstRefund.processed, 1);
    expect(firstRefund.rejected, 0);
    var db = await database.database;
    expect((await db.query('orders')).single['payment_status'], 'paid');

    await receive(
      type: 'refund',
      id: 'refund-2',
      key: 'refund:refund-2',
      payload: refund('refund-2', 'terminal-payment-2'),
      receivedAt: 4000,
    );
    final secondRefund = await processor.processReceived();
    expect(secondRefund.processed, 1);
    expect(secondRefund.rejected, 0);
    expect((await db.query('orders')).single['payment_status'], 'refunded');

    await receive(
      type: 'order',
      id: 'order-1',
      key: 'order:order-1:refunded',
      payload: {
        'id': 'order-1',
        'payment_status': 'refunded',
        'updated_at_utc_ms': 5000,
      },
      receivedAt: 5000,
    );
    final orderStatus = await processor.processReceived();
    expect(orderStatus.processed, 1);
    expect(orderStatus.rejected, 0);

    await receive(
      type: 'refund',
      id: 'refund-1',
      key: 'refund:refund-1-identical-retry',
      payload: refund('refund-1', 'terminal-payment-1'),
      receivedAt: 5500,
    );
    final identicalRetry = await processor.processReceived();
    expect(identicalRetry.processed, 1);
    expect(identicalRetry.rejected, 0);

    await receive(
      type: 'refund',
      id: 'refund-1',
      key: 'refund:refund-1-conflict',
      payload: refund('refund-1', 'terminal-payment-1', reason: 'Different reason'),
      receivedAt: 6000,
    );
    final conflict = await processor.processReceived();
    expect(conflict.processed, 0);
    expect(conflict.rejected, 1);

    expect(await db.query('refunds'), hasLength(2));
    expect(await db.query('payments', where: "status = 'refunded'"), hasLength(2));
    expect((await inbox.getEventStatus(
      sourceDeviceId: deviceId,
      idempotencyKey: 'refund:refund-1-conflict',
    ))?['status'], 'rejected');
    expect(await db.query('audit_logs',
      where: "action = 'terminal_refund_synced'"), hasLength(2));
  });

  test('applies terminal order cancellation lifecycle updates idempotently', () async {
    await syncOrder();

    Map<String, Object?> cancellation() => {
      'id': 'order-1',
      'status': 'cancelled',
      'updated_at_utc_ms': 2000,
    };

    await receive(
      type: 'order',
      id: 'order-1',
      key: 'order:order-1:cancelled',
      payload: cancellation(),
      receivedAt: 2000,
    );
    final first = await processor.processReceived();
    expect(first.processed, 1, reason: 'Deferred ingredient movement: ${(await inbox.getEventStatus(sourceDeviceId: deviceId, idempotencyKey: 'ingredient-sale-original'))?['last_error']}');
    expect(first.rejected, 0);

    await receive(
      type: 'order',
      id: 'order-1',
      key: 'order:order-1:cancelled-retry',
      payload: cancellation(),
      receivedAt: 3000,
    );
    final retry = await processor.processReceived();
    expect(retry.processed, 1);
    expect(retry.rejected, 0);

    final db = await database.database;
    expect((await db.query('orders')).single['status'], 'cancelled');
    expect(await db.query('audit_logs',
      where: "action = 'terminal_order_status_synced'"), hasLength(1));
  });

  test('completes a terminal order only after served and fully paid', () async {
    await syncOrder();

    await receive(
      type: 'order',
      id: 'order-1',
      key: 'order:order-1:premature-completion',
      payload: {
        'id': 'order-1',
        'status': 'completed',
        'updated_at_utc_ms': 2000,
      },
      receivedAt: 2000,
    );
    final premature = await processor.processReceived();
    expect(premature.processed, 0);
    expect(premature.rejected, 1);
    expect((await (await database.database).query('orders')).single['status'], 'placed');

    for (final status in ['preparing', 'ready', 'served']) {
      const ticketId = 'terminal-ticket-completion';
      await receive(
        type: 'kot_ticket',
        id: ticketId,
        key: 'kot:$ticketId:$status',
        payload: {
          'id': ticketId,
          'order_id': 'order-1',
          'status': status,
          'updated_at_utc_ms': 3000 + ['preparing', 'ready', 'served'].indexOf(status),
        },
        receivedAt: 3000 + ['preparing', 'ready', 'served'].indexOf(status),
      );
      final result = await processor.processReceived();
      expect(result.processed, 1);
      expect(result.rejected, 0);
    }

    await receive(
      type: 'payment',
      id: 'terminal-payment-completion',
      key: 'payment:terminal-payment-completion',
      payload: {
        'id': 'terminal-payment-completion',
        'order_id': 'order-1',
        'method': 'cash',
        'amount_paise': 1000,
        'reference_number': null,
        'created_at_utc_ms': 4000,
      },
      receivedAt: 4000,
    );
    final payment = await processor.processReceived();
    expect(payment.processed, 1);
    expect(payment.rejected, 0);

    await receive(
      type: 'order',
      id: 'order-1',
      key: 'order:order-1:completed',
      payload: {
        'id': 'order-1',
        'status': 'completed',
        'updated_at_utc_ms': 5000,
      },
      receivedAt: 5000,
    );
    final completed = await processor.processReceived();
    expect(completed.processed, 1);
    expect(completed.rejected, 0);

    final db = await database.database;
    final order = (await db.query('orders')).single;
    expect(order['status'], 'completed');
    expect(order['payment_status'], 'paid');
    expect(await db.query('audit_logs',
      where: "action = 'terminal_order_status_synced'"), hasLength(1));
  });

  test('rejects order sync retries that change the persisted item snapshot', () async {
    await syncOrder();

    await receive(
      type: 'order',
      id: 'order-1',
      key: 'order:terminal:1-conflicting-item',
      payload: {
        'id': 'order-1',
        'order_number': 'T-1',
        'order_type': 'takeaway',
        'subtotal_paise': 1000,
        'tax_paise': 0,
        'total_paise': 1000,
        'created_at_utc_ms': 1000,
        'items': [
          {
            'id': 'item-1',
            'item_name_snapshot': 'Coffee',
            'quantity_milli': 1000,
            'unit_price_paise': 1000,
            'tax_rate_basis_points': 0,
            'discount_paise': 0,
            'line_total_paise': 1000,
            'created_at_utc_ms': 1000,
          },
        ],
      },
      receivedAt: 2000,
    );

    final conflict = await processor.processReceived();
    expect(conflict.processed, 0);
    expect(conflict.rejected, 1);

    // A byte-for-byte equivalent business snapshot remains a safe retry.
    await receive(
      type: 'order',
      id: 'order-1',
      key: 'order:terminal:1-identical-retry',
      payload: {
        'id': 'order-1',
        'order_number': 'T-1',
        'order_type': 'takeaway',
        'subtotal_paise': 1000,
        'tax_paise': 0,
        'total_paise': 1000,
        'created_at_utc_ms': 1000,
        'items': [
          {
            'id': 'item-1',
            'sku_snapshot': 'TEA-001',
            'item_name_snapshot': 'Tea',
            'quantity_milli': 1000,
            'unit_price_paise': 1000,
            'tax_rate_basis_points': 0,
            'discount_paise': 0,
            'line_total_paise': 1000,
            'created_at_utc_ms': 1000,
          },
        ],
      },
      receivedAt: 3000,
    );
    final retry = await processor.processReceived();
    expect(retry.processed, 1);
    expect(retry.rejected, 0);

    final db = await database.database;
    expect(await db.query('orders'), hasLength(1));
    final items = await db.query('order_items');
    expect(items, hasLength(1));
    expect(items.single['item_name_snapshot'], 'Tea');
    expect((await inbox.getEventStatus(
      sourceDeviceId: deviceId,
      idempotencyKey: 'order:terminal:1-conflicting-item',
    ))?['status'], 'rejected');
    expect((await inbox.getEventStatus(
      sourceDeviceId: deviceId,
      idempotencyKey: 'order:terminal:1-identical-retry',
    ))?['status'], 'processed');
  });

  test('rejects conflicting synced payment reference retries but accepts normalized matches', () async {
    await syncOrder();

    Map<String, Object?> paymentPayload(String reference) => {
      'id': 'terminal-payment-1',
      'order_id': 'order-1',
      'method': 'upi',
      'amount_paise': 500,
      'reference_number': reference,
      'created_at_utc_ms': 2000,
    };

    await receive(
      type: 'payment',
      id: 'terminal-payment-1',
      key: 'payment:terminal:1',
      payload: paymentPayload('UPI-ORIGINAL'),
      receivedAt: 2000,
    );
    final first = await processor.processReceived();
    expect(first.processed, 1);
    expect(first.rejected, 0);

    await receive(
      type: 'payment',
      id: 'terminal-payment-1',
      key: 'payment:terminal:1-conflict',
      payload: paymentPayload('UPI-CHANGED'),
      receivedAt: 3000,
    );
    final conflict = await processor.processReceived();
    expect(conflict.processed, 0);
    expect(conflict.rejected, 1);

    await receive(
      type: 'payment',
      id: 'terminal-payment-1',
      key: 'payment:terminal:1-normalized-retry',
      payload: paymentPayload('  UPI-ORIGINAL  '),
      receivedAt: 4000,
    );
    final retry = await processor.processReceived();
    expect(retry.processed, 1);
    expect(retry.rejected, 0);

    final db = await database.database;
    expect(await db.query('payments'), hasLength(1));
    expect((await db.query('payments')).single['reference_number'], 'UPI-ORIGINAL');
    expect((await inbox.getEventStatus(
      sourceDeviceId: deviceId,
      idempotencyKey: 'payment:terminal:1-conflict',
    ))?['status'], 'rejected');
    expect((await inbox.getEventStatus(
      sourceDeviceId: deviceId,
      idempotencyKey: 'payment:terminal:1-normalized-retry',
    ))?['status'], 'processed');
  });

  test('isolates identical local keys across terminals and rejects cross-terminal order replay', () async {
    await syncOrder();
    final second = await DeviceRepository(database).registerTerminal(
      actor: owner, deviceName: 'Front counter');

    final secondPayload = {
      'id': 'order-2',
      'order_number': 'T-2',
      'order_type': 'takeaway',
      'subtotal_paise': 1000,
      'tax_paise': 0,
      'total_paise': 1000,
      'created_at_utc_ms': 2000,
      'items': [
        {
          'id': 'item-2',
          'item_name_snapshot': 'Tea',
          'quantity_milli': 1000,
          'unit_price_paise': 1000,
          'tax_rate_basis_points': 0,
          'discount_paise': 0,
          'line_total_paise': 1000,
          'created_at_utc_ms': 2000,
        },
      ],
    };
    await inbox.receive(
      sourceDeviceId: second.deviceId,
      pairingToken: second.pairingToken,
      entityType: 'order',
      entityId: 'order-2',
      operation: 'upsert',
      idempotencyKey: 'order:terminal:1',
      payload: secondPayload,
      receivedAtUtcMs: 2000,
    );
    final secondResult = await processor.processReceived();
    expect(secondResult.processed, 1);
    expect(secondResult.rejected, 0);

    // A different terminal cannot replay an already accepted order ID,
    // even if it supplies an identical total and a different inbox key.
    await inbox.receive(
      sourceDeviceId: second.deviceId,
      pairingToken: second.pairingToken,
      entityType: 'order',
      entityId: 'order-1',
      operation: 'upsert',
      idempotencyKey: 'cross-terminal-replay',
      payload: {
        ...secondPayload,
        'id': 'order-1',
        'order_number': 'T-1',
      },
      receivedAtUtcMs: 3000,
    );
    final replayResult = await processor.processReceived();
    expect(replayResult.processed, 0);
    expect(replayResult.rejected, 1);
    final orders = await (await database.database).query('orders');
    expect(orders, hasLength(2));
    expect(orders.map((row) => row['device_id']).toSet(),
      {deviceId, second.deviceId});
  });

  test('applies a SKU-mapped terminal restock once using master quantity', () async {
    final itemId = await MenuRepository(database).saveMenuItem(
      actor: owner, name: 'Tea', sku: 'TEA-001', pricePaise: 1000,
      taxRateBasisPoints: 0, isVegetarian: true);
    await StockRepository(database).enableTracking(
      actor: owner, menuItemId: itemId, openingQuantityMilli: 10000,
      lowStockThresholdMilli: 1000, idempotencyKey: 'master-opening');
    await receive(
      type: 'stock_movement',
      id: 'terminal-restock-1',
      key: 'terminal-restock-1',
      payload: {
        'sku': 'TEA-001',
        'movement_type': 'restock',
        'quantity_delta_milli': 3000,
        // This terminal snapshot must never overwrite the master's quantity.
        'stock_after_milli': 999999,
        'idempotency_key': 'terminal-restock-1',
        'reason': 'Supplier delivery',
        'created_at_utc_ms': 2000,
      },
      receivedAt: 2000,
    );

    final result = await processor.processReceived();
    expect(result.processed, 1);
    expect(result.rejected, 0);
    final db = await database.database;
    expect((await db.query('menu_items', where: 'id = ?', whereArgs: [itemId]))
        .single['stock_quantity_milli'], 13000);
    expect(await db.query('stock_movements',
      where: 'idempotency_key = ?',
      whereArgs: ['sync:$deviceId:terminal-restock-1']), hasLength(1));
    expect(await db.query('audit_logs',
      where: "action = 'terminal_stock_movement_synced'"), hasLength(1));
  });

  test('rejects stock movement retries that change SKU or reason', () async {
    final teaId = await MenuRepository(database).saveMenuItem(
      actor: owner, name: 'Tea', sku: 'TEA-001', pricePaise: 1000,
      taxRateBasisPoints: 0, isVegetarian: true);
    final coffeeId = await MenuRepository(database).saveMenuItem(
      actor: owner, name: 'Coffee', sku: 'COF-001', pricePaise: 1200,
      taxRateBasisPoints: 0, isVegetarian: true);
    await StockRepository(database).enableTracking(
      actor: owner, menuItemId: teaId, openingQuantityMilli: 10000,
      lowStockThresholdMilli: 1000, idempotencyKey: 'tea-opening');
    await StockRepository(database).enableTracking(
      actor: owner, menuItemId: coffeeId, openingQuantityMilli: 5000,
      lowStockThresholdMilli: 1000, idempotencyKey: 'coffee-opening');

    Map<String, Object?> movement({
      String sku = 'TEA-001',
      String reason = 'Supplier delivery',
    }) => {
      'sku': sku,
      'movement_type': 'restock',
      'quantity_delta_milli': 3000,
      'idempotency_key': 'terminal-restock-idempotent',
      'reason': reason,
      'created_at_utc_ms': 2000,
    };

    await receive(
      type: 'stock_movement',
      id: 'terminal-restock-idempotent',
      key: 'stock-original',
      payload: movement(),
      receivedAt: 2000,
    );
    final first = await processor.processReceived();
    expect(first.processed, 1);
    expect(first.rejected, 0);

    // An identical event delivered under a new inbox receipt is a safe retry.
    await receive(
      type: 'stock_movement',
      id: 'terminal-restock-idempotent',
      key: 'stock-identical-retry',
      payload: movement(),
      receivedAt: 3000,
    );
    final retry = await processor.processReceived();
    expect(retry.processed, 1);
    expect(retry.rejected, 0);

    await receive(
      type: 'stock_movement',
      id: 'terminal-restock-idempotent',
      key: 'stock-conflicting-sku',
      payload: movement(sku: 'COF-001'),
      receivedAt: 4000,
    );
    final skuConflict = await processor.processReceived();
    expect(skuConflict.processed, 0);
    expect(skuConflict.rejected, 1);

    await receive(
      type: 'stock_movement',
      id: 'terminal-restock-idempotent',
      key: 'stock-conflicting-reason',
      payload: movement(reason: 'Different supplier delivery'),
      receivedAt: 5000,
    );
    final reasonConflict = await processor.processReceived();
    expect(reasonConflict.processed, 0);
    expect(reasonConflict.rejected, 1);

    final db = await database.database;
    expect((await db.query('menu_items',
      where: 'id = ?', whereArgs: [teaId])).single['stock_quantity_milli'], 13000);
    expect((await db.query('menu_items',
      where: 'id = ?', whereArgs: [coffeeId])).single['stock_quantity_milli'], 5000);
    expect(await db.query('stock_movements',
      where: 'idempotency_key = ?',
      whereArgs: ['sync:$deviceId:terminal-restock-idempotent']), hasLength(1));
    expect((await inbox.getEventStatus(
      sourceDeviceId: deviceId,
      idempotencyKey: 'stock-identical-retry'))?['status'], 'processed');
    expect((await inbox.getEventStatus(
      sourceDeviceId: deviceId,
      idempotencyKey: 'stock-conflicting-sku'))?['status'], 'rejected');
    expect((await inbox.getEventStatus(
      sourceDeviceId: deviceId,
      idempotencyKey: 'stock-conflicting-reason'))?['status'], 'rejected');
  });

  test('rejects stock movements with missing or unknown shared SKU', () async {
    await receive(
      type: 'stock_movement',
      id: 'stock-no-sku',
      key: 'stock-no-sku',
      payload: {
        'sku': null,
        'movement_type': 'restock',
        'quantity_delta_milli': 1000,
        'idempotency_key': 'stock-no-sku',
        'reason': 'Delivery',
        'created_at_utc_ms': 2000,
      },
    );
    final result = await processor.processReceived();
    expect(result.processed, 0);
    expect(result.rejected, 1);
    final event = await inbox.getEventStatus(sourceDeviceId: deviceId, idempotencyKey: 'stock-no-sku');
    expect(event?['status'], 'rejected');
  });

  test('rejects opening balances and prevents negative master stock', () async {
    final itemId = await MenuRepository(database).saveMenuItem(
      actor: owner, name: 'Tea', sku: 'TEA-001', pricePaise: 1000,
      taxRateBasisPoints: 0, isVegetarian: true);
    await StockRepository(database).enableTracking(
      actor: owner, menuItemId: itemId, openingQuantityMilli: 1000,
      lowStockThresholdMilli: 0, idempotencyKey: 'master-opening');

    await receive(
      type: 'stock_movement',
      id: 'terminal-opening',
      key: 'terminal-opening',
      payload: {
        'sku': 'TEA-001',
        'movement_type': 'opening',
        'quantity_delta_milli': 5000,
        'idempotency_key': 'terminal-opening',
        'reason': 'Opening stock',
        'created_at_utc_ms': 2000,
      },
    );
    await receive(
      type: 'stock_movement',
      id: 'terminal-negative',
      key: 'terminal-negative',
      payload: {
        'sku': 'TEA-001',
        'movement_type': 'adjustment',
        'quantity_delta_milli': -2000,
        'idempotency_key': 'terminal-negative',
        'reason': 'Correction',
        'created_at_utc_ms': 3000,
      },
      receivedAt: 3000,
    );

    final result = await processor.processReceived();
    expect(result.processed, 0);
    expect(result.rejected, 2);
    final db = await database.database;
    expect((await db.query('menu_items', where: 'id = ?', whereArgs: [itemId]))
        .single['stock_quantity_milli'], 1000);
  });

  test('applies terminal KOT status transitions to the matching master ticket', () async {
    await syncOrder();
    final db = await database.database;
    final masterTicket = (await db.query('kot_tickets')).single;
    expect(masterTicket['status'], 'queued');

    for (final status in ['preparing', 'ready', 'served']) {
      const eventId = 'terminal-ticket-1';
      await receive(
        type: 'kot_ticket',
        id: eventId,
        key: 'kot:$eventId:$status',
        payload: {
          'id': eventId,
          'order_id': 'order-1',
          'status': status,
          'updated_at_utc_ms': 2000 + ['preparing', 'ready', 'served'].indexOf(status),
        },
        receivedAt: 2000 + ['preparing', 'ready', 'served'].indexOf(status),
      );
      final result = await processor.processReceived();
      expect(result.processed, 1);
      expect(result.rejected, 0);
    }

    expect((await db.query('kot_tickets')).single['status'], 'served');
    expect((await db.query('kot_items')).single['status'], 'served');
    expect((await db.query('orders')).single['status'], 'served');
    expect(await db.query('audit_logs',
      where: "action = 'terminal_kot_status_synced'"), hasLength(3));
  });

  test('rejects out-of-order KOT transitions without mutating master state', () async {
    await syncOrder();
    await receive(
      type: 'kot_ticket',
      id: 'terminal-ticket-ready',
      key: 'kot:terminal-ticket-ready:ready',
      payload: {
        'id': 'terminal-ticket-ready',
        'order_id': 'order-1',
        'status': 'ready',
        'updated_at_utc_ms': 3000,
      },
      receivedAt: 3000,
    );

    final result = await processor.processReceived();
    expect(result.processed, 0);
    expect(result.rejected, 1);
    final db = await database.database;
    expect((await db.query('kot_tickets')).single['status'], 'queued');
    final event = await inbox.getEventStatus(sourceDeviceId: deviceId, idempotencyKey: 'kot:terminal-ticket-ready:ready');
    expect(event?['status'], 'rejected');
    expect(event?['last_error'], 'Kitchen ticket cannot move from queued to ready.');
  });

  test('rejects KOT status events for orders owned by another terminal', () async {
    await syncOrder();
    await receive(
      type: 'kot_ticket',
      id: 'terminal-ticket-preparing',
      key: 'kot:terminal-ticket-preparing:preparing',
      payload: {
        'id': 'terminal-ticket-preparing',
        'order_id': 'order-1',
        'status': 'preparing',
        'updated_at_utc_ms': 3000,
      },
      receivedAt: 3000,
    );

    // Change the event source after receipt to simulate a forged cross-device
    // reference; the processor must bind the order to the authenticated source.
    final db = await database.database;
    final changed = await db.update(
      'sync_inbox',
      {'source_device_id': 'another-device'},
      where: 'entity_id = ?',
      whereArgs: ['terminal-ticket-preparing'],
    );
    expect(changed, 1);

    final result = await processor.processReceived();
    expect(result.processed, 0);
    expect(result.rejected, 1);
    expect((await db.query('kot_tickets')).single['status'], 'queued');
  });
  test('defers split bill payments until source order and split allocation arrive', () async {
    await receive(type: 'payment', id: 'split-payment-1', key: 'payment:split-payment-1',
      payload: {
        'id': 'split-payment-1', 'order_id': 'split-order-1', 'bill_id': 'split-bill-1',
        'method': 'cash', 'amount_paise': 500, 'reference_number': null,
        'created_at_utc_ms': 3000,
      }, receivedAt: 1000);
    await receive(type: 'split_bill', id: 'split-bill-1', key: 'split-bill:split-bill-1',
      payload: {
        'id': 'split-bill-1', 'order_id': 'split-order-1',
        'bill_number': 'T-SPLIT-B01', 'total_paise': 1000,
        'discount_paise': 0, 'service_charge_paise': 0,
        'idempotency_key': 'split-request:0', 'created_at_utc_ms': 2000,
        'items': [
          {'id': 'split-line-1', 'order_item_id': 'split-item-1',
            'quantity_milli': 1000, 'line_total_paise': 1000},
        ],
      }, receivedAt: 2000);
    await receive(type: 'order', id: 'split-order-1', key: 'order:split-order-1',
      payload: {
        'id': 'split-order-1', 'order_number': 'T-SPLIT',
        'order_type': 'takeaway', 'subtotal_paise': 1000,
        'discount_paise': 0, 'service_charge_paise': 0,
        'tax_paise': 0, 'total_paise': 1000, 'created_at_utc_ms': 1000,
        'items': [
          {'id': 'split-item-1', 'item_name_snapshot': 'Tea',
            'quantity_milli': 1000, 'unit_price_paise': 1000,
            'tax_rate_basis_points': 0, 'discount_paise': 0,
            'line_total_paise': 1000, 'created_at_utc_ms': 1000},
        ],
      }, receivedAt: 3000);

    final result = await processor.processReceived();
    expect(result.processed, 3);
    expect(result.rejected, 0);
    final db = await database.database;
    final payment = (await db.query('payments',
      where: 'id = ?', whereArgs: ['split-payment-1'])).single;
    expect(payment['bill_id'], 'split-bill-1');
    expect((await db.query('split_bills',
      where: 'id = ?', whereArgs: ['split-bill-1'])).single['status'], 'open');
  });


  test('syncs receipt print history to master once with terminal audit identity', () async {
    await syncOrder();
    final receiptPayload = <String, Object?>{
      'id': 'terminal-receipt-1',
      'order_id': 'order-1',
      'bill_id': null,
      'format': 'pdf',
      'idempotency_key': 'receipt-print-key-1',
      'printed_by_user_id': owner.user.id,
      'created_at_utc_ms': 2500,
    };
    await receive(
      type: 'receipt_print',
      id: 'terminal-receipt-1',
      key: 'receipt-event-1',
      payload: receiptPayload,
      receivedAt: 2500,
    );
    final first = await processor.processReceived();
    expect(first.processed, 1);
    expect(first.rejected, 0);

    await receive(
      type: 'receipt_print',
      id: 'terminal-receipt-1',
      key: 'receipt-event-retry-1',
      payload: receiptPayload,
      receivedAt: 2501,
    );
    final retry = await processor.processReceived();
    expect(retry.processed, 1);
    expect(retry.rejected, 0);

    final saved = await (await database.database).query(
      'receipt_prints',
      where: 'idempotency_key = ?',
      whereArgs: ['sync:$deviceId:receipt-print-key-1'],
    );
    expect(saved, hasLength(1));
    expect(saved.single['order_id'], 'order-1');
    expect(saved.single['format'], 'pdf');
    expect(saved.single['printed_by_user_id'], isNull);

    final audit = await (await database.database).query(
      'audit_logs',
      where: 'action = ? AND entity_type = ?',
      whereArgs: ['terminal_receipt_print_synced', 'receipt_print'],
    );
    expect(audit, hasLength(1));
    expect(audit.single['details_json'], contains(deviceId));
    expect(audit.single['details_json'], contains(owner.user.id));
  });

  test('applies modifier catalogue group option and SKU assignment idempotently', () async {
    final itemId = await MenuRepository(database).saveMenuItem(
      actor: owner, name: 'Paneer Tikka', sku: 'PANEER-TIKKA',
      pricePaise: 20000, taxRateBasisPoints: 500, isVegetarian: true);
    await receive(type: 'menu_customization', id: 'group-size', key: 'menu:group:size',
      payload: {
        'kind': 'group', 'id': 'group-size', 'name': 'Size',
        'modifier_type': 'variant', 'selection_min': 1, 'selection_max': 1,
        'is_active': 1, 'created_at_utc_ms': 1000, 'updated_at_utc_ms': 1000,
      }, receivedAt: 1000);
    await receive(type: 'menu_customization', id: 'option-large', key: 'menu:option:large',
      payload: {
        'kind': 'option', 'id': 'option-large', 'group_id': 'group-size',
        'name': 'Large', 'price_delta_paise': 5000, 'is_available': 1,
        'sort_order': 0, 'created_at_utc_ms': 1001, 'updated_at_utc_ms': 1001,
      }, receivedAt: 1001);
    await receive(type: 'menu_customization', id: 'PANEER-TIKKA:group-size',
      key: 'menu:assignment:paneer-size', payload: {
        'kind': 'assignment', 'sku': 'PANEER-TIKKA', 'group_id': 'group-size',
        'assigned': true, 'sort_order': 0,
      }, receivedAt: 1002);

    final result = await processor.processReceived();
    expect(result.processed, 3);
    expect(result.rejected, 0);
    final db = await database.database;
    expect(await db.query('menu_modifier_groups',
      where: 'id = ?', whereArgs: ['group-size']), hasLength(1));
    expect(await db.query('menu_modifier_options',
      where: 'id = ?', whereArgs: ['option-large']), hasLength(1));
    expect(await db.query('menu_item_modifier_groups',
      where: 'menu_item_id = ? AND group_id = ?',
      whereArgs: [itemId, 'group-size']), hasLength(1));
  });


  test('isolates identical ingredient movement keys from two terminals', () async {
    final ingredients = IngredientRepository(database);
    final ingredientId = await ingredients.saveIngredient(
      actor: owner, name: 'Rice', unitCode: 'g',
      openingStockMilli: 10000, lowStockThresholdMilli: 1000);
    await syncOrder();

    final secondTerminal = await DeviceRepository(database).registerTerminal(
      actor: owner, deviceName: 'Kitchen terminal 2');
    await inbox.receive(
      sourceDeviceId: secondTerminal.deviceId,
      pairingToken: secondTerminal.pairingToken,
      entityType: 'order',
      entityId: 'order-2',
      operation: 'upsert',
      idempotencyKey: 'order:terminal:2',
      payload: {
        'id': 'order-2',
        'order_number': 'T-2',
        'order_type': 'takeaway',
        'subtotal_paise': 1000,
        'tax_paise': 0,
        'total_paise': 1000,
        'created_at_utc_ms': 1001,
        'items': [{
          'id': 'item-2',
          'sku_snapshot': 'TEA-001',
          'item_name_snapshot': 'Tea',
          'quantity_milli': 1000,
          'unit_price_paise': 1000,
          'tax_rate_basis_points': 0,
          'discount_paise': 0,
          'line_total_paise': 1000,
          'created_at_utc_ms': 1001,
        }],
      },
      receivedAtUtcMs: 1001,
    );
    final orders = await processor.processReceived();
    expect(orders.processed, 1);
    expect(orders.rejected, 0);

    const sharedLocalKey = 'recipe-sale:local-sequence-1';
    Map<String, Object?> movementPayload(String orderId) => {
      'ingredient_id': ingredientId,
      'movement_type': 'recipe_sale',
      'quantity_delta_milli': -1500,
      'reference_id': orderId,
      'idempotency_key': sharedLocalKey,
      'reason': 'Terminal recipe sale',
      'created_at_utc_ms': 2000,
    };
    await Future.wait([
      receive(type: 'ingredient_movement', id: sharedLocalKey,
        key: 'terminal-one-movement', payload: movementPayload('order-1'),
        receivedAt: 2000),
      inbox.receive(
        sourceDeviceId: secondTerminal.deviceId,
        pairingToken: secondTerminal.pairingToken,
        entityType: 'ingredient_movement',
        entityId: sharedLocalKey,
        operation: 'upsert',
        idempotencyKey: 'terminal-two-movement',
        payload: movementPayload('order-2'),
        receivedAtUtcMs: 2001,
      ),
    ]);

    final movements = await processor.processReceived();
    expect(movements.processed, 2);
    expect(movements.rejected, 0);
    final db = await database.database;
    expect((await db.query('ingredients', where: 'id = ?',
      whereArgs: [ingredientId])).single['stock_quantity_milli'], 7000);
    expect(await db.query('ingredient_movements',
      where: 'idempotency_key IN (?, ?)',
      whereArgs: [
        'sync:$deviceId:$sharedLocalKey',
        'sync:${secondTerminal.deviceId}:$sharedLocalKey',
      ]), hasLength(2));
  });

  test('applies terminal recipe ingredient movement once and rejects conflicting replay', () async {
    final ingredients = IngredientRepository(database);
    final ingredientId = await ingredients.saveIngredient(
      actor: owner, name: 'Flour', unitCode: 'g',
      openingStockMilli: 10000, lowStockThresholdMilli: 1000,
    );
    await syncOrder();

    Map<String, Object?> payload({
      int delta = -1500,
      String reason = 'Order T-1',
    }) => {
      'ingredient_id': ingredientId,
      'movement_type': 'recipe_sale',
      'quantity_delta_milli': delta,
      // A terminal's stock_after value must never overwrite master quantity.
      'stock_after_milli': 999999,
      'reference_id': 'order-1',
      'idempotency_key': 'recipe-sale:order-1:$ingredientId',
      'reason': reason,
      'created_at_utc_ms': 2000,
    };

    await receive(
      type: 'ingredient_movement',
      id: 'recipe-sale:order-1:$ingredientId',
      key: 'ingredient-sale-original',
      payload: payload(),
      receivedAt: 2000,
    );
    final first = await processor.processReceived();
    final originalStatus = await inbox.getEventStatus(
      sourceDeviceId: deviceId, idempotencyKey: 'ingredient-sale-original');
    if (first.processed != 1 || first.rejected != 0) {
      throw StateError('Ingredient sync diagnostic: processed=${first.processed}, rejected=${first.rejected}, inbox=${originalStatus?['status']}, last_error=${originalStatus?['last_error']}');
    }
    expect(first.processed, 1,
      reason: 'Ingredient event status: ${originalStatus?['status']}; error: ${originalStatus?['last_error']}');
    expect(first.rejected, 0);

    // A retry under another inbox receipt is applied without a second deduction.
    await receive(
      type: 'ingredient_movement',
      id: 'recipe-sale:order-1:$ingredientId',
      key: 'ingredient-sale-retry',
      payload: payload(),
      receivedAt: 2001,
    );
    final retry = await processor.processReceived();
    expect(retry.processed, 1);
    expect(retry.rejected, 0);

    // Same movement identity with changed data is a conflict, not another delta.
    await receive(
      type: 'ingredient_movement',
      id: 'recipe-sale:order-1:$ingredientId',
      key: 'ingredient-sale-conflict',
      payload: payload(reason: 'Changed reason'),
      receivedAt: 2002,
    );
    final conflict = await processor.processReceived();
    expect(conflict.processed, 0);
    expect(conflict.rejected, 1);

    final db = await database.database;
    expect((await db.query('ingredients',
      where: 'id = ?', whereArgs: [ingredientId])).single['stock_quantity_milli'], 8500);
    expect(await db.query('ingredient_movements',
      where: 'idempotency_key = ?',
      whereArgs: ['sync:$deviceId:recipe-sale:order-1:$ingredientId']), hasLength(1));
    expect((await inbox.getEventStatus(
      sourceDeviceId: deviceId,
      idempotencyKey: 'ingredient-sale-retry'))?['status'], 'processed');
    expect((await inbox.getEventStatus(
      sourceDeviceId: deviceId,
      idempotencyKey: 'ingredient-sale-conflict'))?['status'], 'rejected');
  });


  test('synchronizes station configuration, multi-station KOTs and item events idempotently', () async {
    final teaId = await MenuRepository(database).saveMenuItem(
      actor: owner, name: 'Tea', sku: 'TEA-001', pricePaise: 1000,
      taxRateBasisPoints: 0, isVegetarian: true);
    await MenuRepository(database).saveMenuItem(
      actor: owner, name: 'Dosa', sku: 'DOSA-001', pricePaise: 2000,
      taxRateBasisPoints: 0, isVegetarian: true);

    await receive(type: 'kitchen_station', id: 'station-drinks',
      key: 'station:drinks:v1', payload: {
        'id': 'station-drinks', 'name': 'Drinks', 'printer_id': null,
        'is_active': true, 'sort_order': 1,
        'created_at_utc_ms': 1000, 'updated_at_utc_ms': 1000,
      });
    expect((await processor.processReceived()).processed, 1);
    await receive(type: 'menu_item_kitchen_station', id: 'TEA-001',
      key: 'route:tea:v1', payload: {
        'sku': 'TEA-001', 'station_id': 'station-drinks',
        'updated_at_utc_ms': 1100,
      }, receivedAt: 1100);
    expect((await processor.processReceived()).processed, 1);

    await receive(type: 'order', id: 'order-multi-kot',
      key: 'order:multi-kot:v1', payload: {
        'id': 'order-multi-kot', 'order_number': 'T-MULTI',
        'order_type': 'takeaway', 'subtotal_paise': 3000,
        'tax_paise': 0, 'total_paise': 3000, 'created_at_utc_ms': 1200,
        'items': [
          {'id': 'order-item-tea', 'sku_snapshot': 'TEA-001',
            'item_name_snapshot': 'Tea', 'quantity_milli': 1000,
            'unit_price_paise': 1000, 'tax_rate_basis_points': 0,
            'discount_paise': 0, 'line_total_paise': 1000,
            'created_at_utc_ms': 1200},
          {'id': 'order-item-dosa', 'sku_snapshot': 'DOSA-001',
            'item_name_snapshot': 'Dosa', 'quantity_milli': 1000,
            'unit_price_paise': 2000, 'tax_rate_basis_points': 0,
            'discount_paise': 0, 'line_total_paise': 2000,
            'created_at_utc_ms': 1200},
        ],
      }, receivedAt: 1200);
    expect((await processor.processReceived()).processed, 1);

    final db = await database.database;
    final tickets = await db.query('kot_tickets',
      where: 'order_id = ?', whereArgs: ['order-multi-kot']);
    expect(tickets, hasLength(2));
    final drinks = tickets.singleWhere((row) => row['station_id'] == 'station-drinks');
    final main = tickets.singleWhere((row) => row['station_id'] == 'default-kitchen');

    await receive(type: 'kot_ticket', id: 'terminal-drinks-ticket',
      key: 'ticket:drinks:preparing', payload: {
        'id': 'terminal-drinks-ticket', 'order_id': 'order-multi-kot',
        'station_id': 'station-drinks', 'status': 'preparing',
        'updated_at_utc_ms': 1300,
      }, receivedAt: 1300);
    expect((await processor.processReceived()).processed, 1);
    expect((await db.query('kot_tickets', where: 'id = ?',
      whereArgs: [drinks['id']])).single['status'], 'preparing');
    expect((await db.query('kot_tickets', where: 'id = ?',
      whereArgs: [main['id']])).single['status'], 'queued');

    final drinksItem = (await db.query('kot_items',
      where: 'kot_ticket_id = ?', whereArgs: [drinks['id']])).single;
    final terminalItemEvent = {
      'id': 'terminal-kot-item-tea', 'order_id': 'order-multi-kot',
      'order_item_id': 'order-item-tea', 'status': 'preparing',
      'updated_at_utc_ms': 1400,
    };
    await receive(type: 'kot_item_status', id: 'terminal-kot-item-tea',
      key: 'item:tea:preparing', payload: terminalItemEvent, receivedAt: 1400);
    expect((await processor.processReceived()).processed, 1);
    expect((await db.query('kot_items', where: 'id = ?',
      whereArgs: [drinksItem['id']])).single['status'], 'preparing');

    await receive(type: 'kot_item_status', id: 'terminal-kot-item-tea',
      key: 'item:tea:preparing-replay', payload: terminalItemEvent, receivedAt: 1500);
    final replay = await processor.processReceived();
    expect(replay.processed, 1);
    expect(replay.rejected, 0);
    // The same transition is already reflected in master state. A replay under
    // a new inbox key is acknowledged without writing a duplicate KOT event.
    expect(await db.query('kot_ticket_events',
      where: 'idempotency_key = ?', whereArgs: ['sync:$deviceId:item:tea:preparing-replay']),
      isEmpty);

    await receive(type: 'kot_item_cancelled', id: 'terminal-kot-item-tea',
      key: 'item:tea:cancelled', payload: {
        'id': 'terminal-kot-item-tea', 'order_id': 'order-multi-kot',
        'order_item_id': 'order-item-tea',
        'reason': 'Customer requested cancellation',
        'updated_at_utc_ms': 1600,
      }, receivedAt: 1600);
    expect((await processor.processReceived()).processed, 1);

    final dosaItem = (await db.rawQuery('''
      SELECT ki.* FROM kot_items ki
      JOIN order_items oi ON oi.id = ki.order_item_id
      WHERE oi.id = 'order-item-dosa'
    ''')).single;
    await receive(type: 'kot_item_modified', id: 'terminal-kot-item-dosa',
      key: 'item:dosa:modified', payload: {
        'id': 'terminal-kot-item-dosa', 'order_id': 'order-multi-kot',
        'order_item_id': 'order-item-dosa', 'quantity_milli': 2000,
        'kitchen_note': 'Less spicy', 'reason': 'Customer changed quantity',
        'updated_at_utc_ms': 1700,
      }, receivedAt: 1700);
    expect((await processor.processReceived()).processed, 1);
    expect((await db.query('kot_items', where: 'id = ?',
      whereArgs: [dosaItem['id']])).single['quantity_milli'], 2000);
    expect(await db.query('kot_ticket_events',
      where: "event_type IN ('item_cancelled', 'item_modified')"), hasLength(2));
    expect(teaId, isNotEmpty);
  });


  test('sync applies merged table groups and removes them after split', () async {
    await receive(type: 'dining_table_section', id: 'default-main-floor', key: 'floor-1-event',
      payload: {'id': 'default-main-floor', 'name': 'Main Floor'});
    await receive(type: 'dining_table', id: 'table-1', key: 'table-1-event',
      payload: {'id': 'table-1', 'name': 'Table 1', 'capacity': 4,
        'section_id': 'default-main-floor', 'is_active': true, 'shape': 'rectangle',
        'position_x': 0.1, 'position_y': 0.2, 'operational_status': 'ready',
        'merge_group_id': 'group-1', 'primary_table_id': 'table-1'});
    await receive(type: 'dining_table', id: 'table-2', key: 'table-2-event',
      payload: {'id': 'table-2', 'name': 'Table 2', 'capacity': 4,
        'section_id': 'default-main-floor', 'is_active': true, 'shape': 'round',
        'position_x': 0.3, 'position_y': 0.4, 'operational_status': 'ready',
        'merge_group_id': 'group-1', 'primary_table_id': 'table-1'});
    final merged = await processor.processReceived();
    expect(merged.processed, 3);
    expect(merged.rejected, 0);
    var db = await database.database;
    expect((await db.query('dining_table_groups', where: 'id = ?', whereArgs: ['group-1'])).single['primary_table_id'], 'table-1');

    await receive(type: 'dining_table', id: 'table-1', key: 'table-1-split',
      payload: {'id': 'table-1', 'merge_group_id': null});
    await receive(type: 'dining_table', id: 'table-2', key: 'table-2-split',
      payload: {'id': 'table-2', 'merge_group_id': null});
    final split = await processor.processReceived();
    expect(split.processed, 2);
    expect(split.rejected, 0);
    db = await database.database;
    expect(await db.query('dining_table_groups', where: 'id = ?', whereArgs: ['group-1']), isEmpty);
  });

  test('applies Web modifier groups and options to the Android legacy catalogue', () async {
    final itemId = await MenuRepository(database).saveMenuItem(
      actor: owner, name: 'Masala Dosa', sku: 'DOSA-PR4', pricePaise: 18000,
    );
    const groupId = 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa';
    const optionId = 'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb';
    await inbox.receiveCloud(
      sourceDeviceId: 'cccccccc-cccc-4ccc-8ccc-cccccccccccc',
      sequenceId: 101, entityType: 'menu_option_group', entityId: groupId,
      operation: 'upsert',
      payload: {
        'id': groupId, 'menu_item_id': itemId, 'name': 'Choose size',
        'option_type': 'variant', 'selection_mode': 'single',
        'is_required': true, 'min_selections': 1, 'max_selections': 1,
        'sort_order': 0, 'is_active': true,
      },
    );
    await inbox.receiveCloud(
      sourceDeviceId: 'cccccccc-cccc-4ccc-8ccc-cccccccccccc',
      sequenceId: 102, entityType: 'menu_item_option', entityId: optionId,
      operation: 'upsert',
      payload: {
        'id': optionId, 'menu_item_id': itemId,
        'option_group_id': groupId, 'name': 'Large',
        'option_type': 'variant', 'price_delta_paise': 4000,
        'sort_order': 0, 'is_active': true,
      },
    );
    final applied = await processor.processReceived();
    expect(applied.processed, 2);
    expect(applied.rejected, 0);
    final db = await database.database;
    expect((await db.query('menu_modifier_groups',
      where: 'id = ?', whereArgs: [groupId])).single['selection_min'], 1);
    expect((await db.query('menu_item_modifier_groups',
      where: 'menu_item_id = ? AND group_id = ?',
      whereArgs: [itemId, groupId])), hasLength(1));
    final option = (await db.query('menu_modifier_options',
      where: 'id = ?', whereArgs: [optionId])).single;
    expect(option['price_delta_paise'], 4000);
    expect(option['group_id'], groupId);
  });

  test('defers Web modifier options until their menu item and group exist', () async {
    const source = 'dddddddd-dddd-4ddd-8ddd-dddddddddddd';
    const itemId = 'eeeeeeee-eeee-4eee-8eee-eeeeeeeeeeee';
    const groupId = 'ffffffff-ffff-4fff-8fff-ffffffffffff';
    const optionId = '99999999-9999-4999-8999-999999999999';
    await inbox.receiveCloud(sourceDeviceId: source, sequenceId: 201,
      entityType: 'menu_item_option', entityId: optionId, operation: 'upsert',
      payload: {'id': optionId, 'menu_item_id': itemId,
        'option_group_id': groupId, 'name': 'Extra cheese',
        'option_type': 'addon', 'price_delta_paise': 2500,
        'is_active': true, 'sort_order': 0});
    var result = await processor.processReceived();
    expect(result.processed, 0);
    expect(result.rejected, 0);
    final db = await database.database;
    await db.insert('menu_items', {
      'id': itemId, 'name': 'Pizza', 'sku': 'PIZZA-PR4',
      'price_paise': 10000, 'tax_rate_basis_points': 0,
      'is_vegetarian': 1, 'is_available': 1, 'sort_order': 0,
      'created_at_utc_ms': 1000, 'updated_at_utc_ms': 1000,
    });
    await inbox.receiveCloud(sourceDeviceId: source, sequenceId: 202,
      entityType: 'menu_option_group', entityId: groupId, operation: 'upsert',
      payload: {'id': groupId, 'menu_item_id': itemId, 'name': 'Extras',
        'option_type': 'addon', 'selection_mode': 'multiple',
        'is_required': false, 'min_selections': 0, 'max_selections': 5,
        'is_active': true, 'sort_order': 0});
    result = await processor.processReceived();
    expect(result.processed, 2);
    expect(result.rejected, 0);
    expect((await db.query('menu_modifier_options',
      where: 'id = ?', whereArgs: [optionId])), hasLength(1));
  });

  test('keeps same-named Web modifier groups separate across menu items', () async {
    final firstItem = await MenuRepository(database).saveMenuItem(
      actor: owner, name: 'Burger', sku: 'BURGER-PR4', pricePaise: 15000,
    );
    final secondItem = await MenuRepository(database).saveMenuItem(
      actor: owner, name: 'Pizza', sku: 'PIZZA-PR4-DUP', pricePaise: 20000,
    );
    const firstGroup = '12121212-1212-4121-8121-121212121212';
    const secondGroup = '34343434-3434-4343-8343-343434343434';
    const source = '56565656-5656-4565-8565-565656565656';
    await inbox.receiveCloud(sourceDeviceId: source, sequenceId: 301,
      entityType: 'menu_option_group', entityId: firstGroup, operation: 'upsert',
      payload: {'id': firstGroup, 'menu_item_id': firstItem, 'name': 'Extras',
        'option_type': 'addon', 'selection_mode': 'multiple',
        'is_required': false, 'min_selections': 0, 'max_selections': 5,
        'is_active': true, 'sort_order': 0});
    await inbox.receiveCloud(sourceDeviceId: source, sequenceId: 302,
      entityType: 'menu_option_group', entityId: secondGroup, operation: 'upsert',
      payload: {'id': secondGroup, 'menu_item_id': secondItem, 'name': 'Extras',
        'option_type': 'addon', 'selection_mode': 'multiple',
        'is_required': false, 'min_selections': 0, 'max_selections': 5,
        'is_active': true, 'sort_order': 0});
    final result = await processor.processReceived();
    expect(result.processed, 2);
    expect(result.rejected, 0);
    final db = await database.database;
    expect(await db.query('menu_modifier_groups',
      where: "name = 'Extras' AND modifier_type = 'addon'"), hasLength(2));
    expect(await db.query('menu_item_modifier_groups',
      where: 'group_id IN (?, ?)', whereArgs: [firstGroup, secondGroup]), hasLength(2));
  });

  test('applies hotel amenity and tariff events through the shared inbox', () async {
    const source = 'a5555555-5555-4555-8555-555555555555';
    const hotel = 'b5555555-5555-4555-8555-555555555555';
    const roomType = 'c5555555-5555-4555-8555-555555555555';
    const amenity = 'd5555555-5555-4555-8555-555555555555';
    const tariff = 'e5555555-5555-4555-8555-555555555555';

    await inbox.receiveCloud(sourceDeviceId: source, sequenceId: 501,
      entityType: 'hotel_property', entityId: hotel, operation: 'upsert',
      payload: {'id': hotel, 'restaurant_id': 'restaurant-hotel'});
    await inbox.receiveCloud(sourceDeviceId: source, sequenceId: 502,
      entityType: 'hotel_room_type', entityId: roomType, operation: 'upsert',
      payload: {'id': roomType, 'hotel_id': hotel, 'name': 'Deluxe'});
    await inbox.receiveCloud(sourceDeviceId: source, sequenceId: 503,
      entityType: 'hotel_amenity', entityId: amenity, operation: 'upsert',
      payload: {'id': amenity, 'hotel_id': hotel, 'name': 'Pool', 'category': 'recreation'});
    await inbox.receiveCloud(sourceDeviceId: source, sequenceId: 504,
      entityType: 'hotel_tariff', entityId: tariff, operation: 'upsert',
      payload: {'id': tariff, 'hotel_id': hotel, 'room_type_id': roomType,
        'name': 'Weekend', 'code': 'WKND', 'base_rate': 8500});

    final result = await processor.processReceived();
    expect(result.processed, 4);
    expect(result.rejected, 0);
    final db = await database.database;
    final amenityRow = (await db.query('hotel_sync_entities',
      where: 'entity_type = ? AND entity_id = ?', whereArgs: ['hotel_amenity', amenity])).single;
    expect(jsonDecode(amenityRow['payload_json'] as String)['name'], 'Pool');
    final tariffRow = (await db.query('hotel_sync_entities',
      where: 'entity_type = ? AND entity_id = ?', whereArgs: ['hotel_tariff', tariff])).single;
    expect(jsonDecode(tariffRow['payload_json'] as String)['room_type_id'], roomType);
  });

  test('applies hotel events transactionally and defers missing dependencies', () async {
    const source = 'a1111111-1111-4111-8111-111111111111';
    const hotel = 'b2222222-2222-4222-8222-222222222222';
    const guest = 'c3333333-3333-4333-8333-333333333333';
    const reservation = 'd4444444-4444-4444-8444-444444444444';
    await inbox.receiveCloud(sourceDeviceId: source, sequenceId: 9,
      entityType: 'hotel_property', entityId: hotel, operation: 'upsert',
      payload: {'id': hotel, 'restaurant_id': 'restaurant-hotel'});
    await inbox.receiveCloud(sourceDeviceId: source, sequenceId: 10,
      entityType: 'hotel_reservation', entityId: reservation, operation: 'upsert',
      payload: {'id': reservation, 'hotel_id': hotel, 'primary_guest_id': guest,
        'booking_reference': 'HT-10'});
    final deferred = await processor.processReceived();
    expect(deferred.processed, 1);
    expect(deferred.rejected, 0);
    final db = await database.database;
    final pending = (await db.query('sync_inbox',
      where: "entity_id = ? AND status = 'received'", whereArgs: [reservation])).single;
    expect(pending['last_error'], contains('hotel_guest'));
    await inbox.receiveCloud(sourceDeviceId: source, sequenceId: 11,
      entityType: 'hotel_guest', entityId: guest, operation: 'upsert',
      payload: {'id': guest, 'hotel_id': hotel, 'full_name': 'Guest One'});
    final applied = await processor.processReceived();
    expect(applied.processed, 2);
    expect(applied.rejected, 0);
    final rows = await db.query('hotel_sync_entities',
      where: 'entity_id IN (?, ?)', whereArgs: [guest, reservation]);
    expect(rows, hasLength(2));
    expect(rows.every((row) => row['is_deleted'] == 0), isTrue);
  });

  test('uses cloud sequence as entity version and ignores stale hotel events', () async {
    const source = 'e5555555-5555-4555-8555-555555555555';
    const hotel = 'f6666666-6666-4666-8666-666666666666';
    const roomType = 'a7777777-7777-4777-8777-777777777777';
    await inbox.receiveCloud(sourceDeviceId: source, sequenceId: 199,
      entityType: 'hotel_property', entityId: hotel, operation: 'upsert',
      payload: {'id': hotel, 'restaurant_id': 'restaurant-hotel'});
    await inbox.receiveCloud(sourceDeviceId: source, sequenceId: 200,
      entityType: 'hotel_room_type', entityId: roomType, operation: 'upsert',
      payload: {'id': roomType, 'hotel_id': hotel, 'name': 'Deluxe'});
    await inbox.receiveCloud(sourceDeviceId: source, sequenceId: 150,
      entityType: 'hotel_room_type', entityId: roomType, operation: 'upsert',
      payload: {'id': roomType, 'hotel_id': hotel, 'name': 'Stale Standard'});
    final result = await processor.processReceived();
    expect(result.processed, 3);
    expect(result.rejected, 0);
    final db = await database.database;
    final entity = (await db.query('hotel_sync_entities',
      where: 'entity_type = ? AND entity_id = ?',
      whereArgs: ['hotel_room_type', roomType])).single;
    expect(jsonDecode(entity['payload_json'] as String)['name'], 'Deluxe');
    final version = (await db.query('sync_entity_versions',
      where: 'entity_type = ? AND entity_id = ?',
      whereArgs: ['hotel_room_type', roomType])).single;
    expect(version['remote_version'], 200);
  });

  test('applies hotel tombstones without deleting historical payload', () async {
    const source = 'b8888888-8888-4888-8888-888888888888';
    const hotel = 'c9999999-9999-4999-8999-999999999999';
    const guest = 'daaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa';
    await inbox.receiveCloud(sourceDeviceId: source, sequenceId: 300,
      entityType: 'hotel_property', entityId: hotel, operation: 'upsert',
      payload: {'id': hotel, 'restaurant_id': 'restaurant-hotel'});
    await inbox.receiveCloud(sourceDeviceId: source, sequenceId: 301,
      entityType: 'hotel_guest', entityId: guest, operation: 'upsert',
      payload: {'id': guest, 'hotel_id': hotel, 'full_name': 'Retained Guest'});
    await inbox.receiveCloud(sourceDeviceId: source, sequenceId: 302,
      entityType: 'hotel_guest', entityId: guest, operation: 'delete',
      payload: {'id': guest, 'hotel_id': hotel, 'full_name': 'Retained Guest'});
    final result = await processor.processReceived();
    expect(result.processed, 3);
    final row = (await (await database.database).query('hotel_sync_entities',
      where: 'entity_id = ?', whereArgs: [guest])).single;
    expect(row['is_deleted'], 1);
    expect(jsonDecode(row['payload_json'] as String)['full_name'], 'Retained Guest');
  });

  test('defers hotel rooms until their building, floor and room type exist', () async {
    const source = 'c1111111-1111-4111-8111-111111111111';
    const hotel = 'c2222222-2222-4222-8222-222222222222';
    const building = 'c3333333-3333-4333-8333-333333333333';
    const floor = 'c4444444-4444-4444-8444-444444444444';
    const roomType = 'c5555555-5555-4555-8555-555555555555';
    const room = 'c6666666-6666-4666-8666-666666666666';

    await inbox.receiveCloud(sourceDeviceId: source, sequenceId: 301,
      entityType: 'hotel_property', entityId: hotel, operation: 'upsert',
      payload: {'id': hotel, 'restaurant_id': 'restaurant-hotel'});
    await inbox.receiveCloud(sourceDeviceId: source, sequenceId: 302,
      entityType: 'hotel_building', entityId: building, operation: 'upsert',
      payload: {'id': building, 'hotel_id': hotel, 'name': 'Main'});
    await inbox.receiveCloud(sourceDeviceId: source, sequenceId: 303,
      entityType: 'hotel_room_type', entityId: roomType, operation: 'upsert',
      payload: {'id': roomType, 'hotel_id': hotel, 'name': 'Deluxe'});
    await inbox.receiveCloud(sourceDeviceId: source, sequenceId: 304,
      entityType: 'hotel_room', entityId: room, operation: 'upsert',
      payload: {'id': room, 'hotel_id': hotel, 'building_id': building,
        'floor_id': floor, 'room_type_id': roomType, 'room_number': '101'});

    final deferred = await processor.processReceived();
    expect(deferred.processed, 3);
    expect(deferred.rejected, 0);
    final db = await database.database;
    final pending = (await db.query('sync_inbox',
      where: "entity_id = ? AND status = 'received'", whereArgs: [room])).single;
    expect(pending['last_error'], contains('hotel_floor'));
    expect(await db.query('hotel_sync_entities',
      where: 'entity_type = ? AND entity_id = ?', whereArgs: ['hotel_room', room]), isEmpty);

    await inbox.receiveCloud(sourceDeviceId: source, sequenceId: 305,
      entityType: 'hotel_floor', entityId: floor, operation: 'upsert',
      payload: {'id': floor, 'hotel_id': hotel, 'building_id': building, 'name': 'First'});
    final applied = await processor.processReceived();
    expect(applied.processed, 2);
    expect(applied.rejected, 0);
    final mirroredRoom = (await db.query('hotel_sync_entities',
      where: 'entity_type = ? AND entity_id = ?', whereArgs: ['hotel_room', room])).single;
    expect(jsonDecode(mirroredRoom['payload_json'] as String)['floor_id'], floor);
  });

  test('rejects hotel room snapshots missing required hierarchy references', () async {
    const source = 'd1111111-1111-4111-8111-111111111111';
    const hotel = 'd2222222-2222-4222-8222-222222222222';
    await inbox.receiveCloud(sourceDeviceId: source, sequenceId: 401,
      entityType: 'hotel_property', entityId: hotel, operation: 'upsert',
      payload: {'id': hotel, 'restaurant_id': 'restaurant-hotel'});
    await inbox.receiveCloud(sourceDeviceId: source, sequenceId: 402,
      entityType: 'hotel_room', entityId: 'd3333333-3333-4333-8333-333333333333',
      operation: 'upsert',
      payload: {'id': 'd3333333-3333-4333-8333-333333333333', 'hotel_id': hotel});
    final result = await processor.processReceived();
    expect(result.processed, 1);
    expect(result.rejected, 1);
    final rejected = (await (await database.database).query('sync_inbox',
      where: "entity_id = ? AND status = 'rejected'",
      whereArgs: ['d3333333-3333-4333-8333-333333333333'])).single;
    expect(rejected['last_error'], contains('building_id'));
  });

}
