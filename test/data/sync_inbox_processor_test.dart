import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:kushigrand_pos/data/app_database.dart';
import 'package:kushigrand_pos/data/auth_repository.dart';
import 'package:kushigrand_pos/data/device_repository.dart';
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



  test('links terminal order items to the master menu by shared SKU', () async {
    final masterMenuItemId = await MenuRepository(database).saveMenuItem(
      actor: owner,
      name: 'Tea',
      sku: 'TEA-001',
      pricePaise: 1000,
      taxRateBasisPoints: 0,
      isVegetarian: true,
    );

    await syncOrder();

    final db = await database.database;
    final orderItem = (await db.query('order_items')).single;
    expect(orderItem['sku_snapshot'], 'TEA-001');
    expect(orderItem['menu_item_id'], masterMenuItemId);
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
    expect(first.processed, 1);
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

  test('ignores stale recipe definitions after a newer recipe has synchronized', () async {
    final menuItemId = await MenuRepository(database).saveMenuItem(
      actor: owner,
      name: 'Tea',
      sku: 'TEA-001',
      pricePaise: 1000,
      taxRateBasisPoints: 0,
      isVegetarian: true,
    );
    final db = await database.database;
    await db.insert('ingredients', {
      'id': 'ingredient-tea-leaves',
      'name': 'Tea leaves',
      'unit_code': 'g',
      'stock_quantity_milli': 10000,
      'low_stock_threshold_milli': 1000,
      'is_active': 1,
      'created_at_utc_ms': 1000,
      'updated_at_utc_ms': 1000,
    });

    Future<void> sendRecipe({
      required String key,
      required int updatedAt,
      required int quantity,
    }) async {
      await receive(
        type: 'recipe',
        id: 'TEA-001',
        key: key,
        payload: {
          'sku': 'TEA-001',
          'updated_at_utc_ms': updatedAt,
          'components': [
            {
              'ingredient_id': 'ingredient-tea-leaves',
              'quantity_per_menu_unit_milli': quantity,
            },
          ],
        },
        receivedAt: updatedAt,
      );
      final result = await processor.processReceived();
      expect(result.processed, 1);
      expect(result.rejected, 0);
    }

    await sendRecipe(key: 'recipe-newer', updatedAt: 3000, quantity: 250);
    await sendRecipe(key: 'recipe-older-delayed', updatedAt: 2000, quantity: 100);

    final components = await db.query(
      'recipe_components',
      where: 'menu_item_id = ?',
      whereArgs: [menuItemId],
    );
    expect(components, hasLength(1));
    expect(components.single['quantity_per_menu_unit_milli'], 250);

    final version = (await db.query(
      'recipe_sync_versions',
      where: 'menu_item_id = ?',
      whereArgs: [menuItemId],
    )).single;
    expect(version['updated_at_utc_ms'], 3000);
    expect(version['source_device_id'], deviceId);
    expect(await db.query(
      'audit_logs',
      where: "action = 'terminal_recipe_definition_synced'",
    ), hasLength(1));
  });

}
