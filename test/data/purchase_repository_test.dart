import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:kushigrand_pos/data/app_database.dart';
import 'package:kushigrand_pos/data/auth_repository.dart';
import 'package:kushigrand_pos/data/device_repository.dart';
import 'package:kushigrand_pos/data/menu_repository.dart';
import 'package:kushigrand_pos/data/purchase_repository.dart';
import 'package:kushigrand_pos/data/stock_repository.dart';
import 'package:kushigrand_pos/data/sync_inbox_processor.dart';
import 'package:kushigrand_pos/data/sync_inbox_repository.dart';

void main() {
  late AppDatabase database;
  late AuthRepository auth;
  late AuthSession owner;
  late PurchaseRepository purchases;
  late StockRepository stock;
  late String supplierId;
  late String teaId;
  late String coffeeId;

  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  setUp(() async {
    database = AppDatabase(databasePath: inMemoryDatabasePath);
    await database.database;
    auth = AuthRepository(database);
    await auth.bootstrapOwner(displayName: 'Owner', pin: '1234');
    owner = await auth.signIn(displayName: 'Owner', pin: '1234');
    final menu = MenuRepository(database);
    teaId = await menu.saveMenuItem(actor: owner, name: 'Tea',
      sku: 'TEA-001', pricePaise: 10000);
    coffeeId = await menu.saveMenuItem(actor: owner, name: 'Coffee',
      sku: 'COFFEE-001', pricePaise: 15000);
    stock = StockRepository(database);
    await stock.enableTracking(actor: owner, menuItemId: teaId,
      openingQuantityMilli: 5000, lowStockThresholdMilli: 1000,
      idempotencyKey: 'opening-tea');
    await stock.enableTracking(actor: owner, menuItemId: coffeeId,
      openingQuantityMilli: 2000, lowStockThresholdMilli: 500,
      idempotencyKey: 'opening-coffee');
    purchases = PurchaseRepository(database);
    supplierId = await purchases.saveSupplier(actor: owner,
      name: 'ABC Distributors', phone: '9876543210',
      email: 'orders@example.com', gstin: '29ABCDE1234F1Z5');
  });

  tearDown(() async => database.close());

  test('receives a multi-line supplier invoice and increases stock atomically', () async {
    final id = await purchases.receivePurchase(actor: owner,
      supplierId: supplierId, invoiceNumber: 'INV-1001',
      idempotencyKey: 'receipt-1001',
      lines: [
        PurchaseLineInput(menuItemId: teaId,
          quantityMilli: 10000, unitCostPaise: 2500),
        PurchaseLineInput(menuItemId: coffeeId,
          quantityMilli: 3000, unitCostPaise: 5000),
      ]);

    final inventory = await stock.getInventory(actor: owner);
    final tea = inventory.singleWhere((row) => row['id'] == teaId);
    final coffee = inventory.singleWhere((row) => row['id'] == coffeeId);
    expect(tea['stock_quantity_milli'], 15000);
    expect(coffee['stock_quantity_milli'], 5000);

    final history = await purchases.getPurchases(actor: owner);
    expect(history, hasLength(1));
    expect(history.single['id'], id);
    expect(history.single['supplier_name'], 'ABC Distributors');
    expect(history.single['invoice_number'], 'INV-1001');
    expect(history.single['total_cost_paise'], 40000);
    expect(history.single['line_count'], 2);

    final details = await purchases.getPurchaseItems(id, actor: owner);
    expect(details, hasLength(2));
    final db = await database.database;
    expect(await db.query('stock_movements',
      where: "movement_type = 'restock' AND reason = ?",
      whereArgs: ['Supplier purchase INV-1001']), hasLength(2));
    expect(await db.query('sync_queue',
      where: "entity_type = 'stock_movement' AND status = 'pending'"), hasLength(2));
    expect(await db.query('audit_logs',
      where: "action = 'purchase_received' AND entity_id = ?", whereArgs: [id]), hasLength(1));
  });

  test('replaying the same receipt idempotency key does not add stock twice', () async {
    final lines = [PurchaseLineInput(menuItemId: teaId,
      quantityMilli: 4000, unitCostPaise: 1000)];
    final first = await purchases.receivePurchase(actor: owner,
      supplierId: supplierId, invoiceNumber: 'INV-REPLAY',
      idempotencyKey: 'same-receipt-key', lines: lines);
    final second = await purchases.receivePurchase(actor: owner,
      supplierId: supplierId, invoiceNumber: 'INV-REPLAY',
      idempotencyKey: 'same-receipt-key', lines: lines);
    expect(second, first);
    expect((await stock.getInventory(actor: owner)).singleWhere(
      (row) => row['id'] == teaId)['stock_quantity_milli'], 9000);
    expect(await purchases.getPurchases(actor: owner), hasLength(1));
  });

  test('rejects a duplicate supplier invoice even with a new idempotency key', () async {
    final lines = [PurchaseLineInput(menuItemId: teaId,
      quantityMilli: 1000, unitCostPaise: 100)];
    await purchases.receivePurchase(actor: owner,
      supplierId: supplierId, invoiceNumber: 'INV-DUP',
      idempotencyKey: 'first-key', lines: lines);
    await expectLater(purchases.receivePurchase(actor: owner,
      supplierId: supplierId, invoiceNumber: 'inv-dup',
      idempotencyKey: 'second-key', lines: lines), throwsA(isA<StateError>()));
    expect(await purchases.getPurchases(actor: owner), hasLength(1));
  });

  test('invalid purchase line rolls back the entire receipt without changing stock', () async {
    await expectLater(purchases.receivePurchase(actor: owner,
      supplierId: supplierId, invoiceNumber: 'INV-ROLLBACK',
      idempotencyKey: 'rollback-key', lines: [
        PurchaseLineInput(menuItemId: teaId,
          quantityMilli: 5000, unitCostPaise: 100),
        const PurchaseLineInput(menuItemId: 'missing-item',
          quantityMilli: 1000, unitCostPaise: 100),
      ]), throwsA(isA<StateError>()));
    final inventory = await stock.getInventory(actor: owner);
    expect(inventory.singleWhere((row) => row['id'] == teaId)['stock_quantity_milli'], 5000);
    expect(await purchases.getPurchases(actor: owner), isEmpty);
  });

  test('requires a valid supplier and inventory permission', () async {
    await expectLater(purchases.saveSupplier(actor: owner, name: '  '),
      throwsA(isA<ArgumentError>()));
    final cashierId = await auth.createStaff(actor: owner,
      displayName: 'Cashier', pin: '2222', role: 'cashier');
    final cashier = await auth.signIn(displayName: 'Cashier', pin: '2222');
    expect(cashier.user.id, cashierId);
    await expectLater(purchases.receivePurchase(actor: cashier,
      supplierId: supplierId, invoiceNumber: 'INV-NO-PERMISSION',
      idempotencyKey: 'no-permission', lines: [
        PurchaseLineInput(menuItemId: teaId,
          quantityMilli: 1000, unitCostPaise: 100),
      ]), throwsA(isA<AuthException>()));
  });
  test('blocks staff without inventory permission from reading supplier and purchase data', () async {
    final purchaseId = await purchases.receivePurchase(actor: owner,
      supplierId: supplierId, invoiceNumber: 'INV-PRIVATE',
      idempotencyKey: 'private-purchase',
      lines: [PurchaseLineInput(menuItemId: teaId,
        quantityMilli: 1000, unitCostPaise: 100)]);
    await auth.createStaff(actor: owner, displayName: 'Purchase Server',
      pin: '6789', role: 'server');
    final server = await auth.signIn(displayName: 'Purchase Server', pin: '6789');
    await expectLater(purchases.getSuppliers(actor: server),
      throwsA(isA<AuthException>()));
    await expectLater(purchases.getPurchases(actor: server),
      throwsA(isA<AuthException>()));
    await expectLater(purchases.getPurchaseItems(purchaseId, actor: server),
      throwsA(isA<AuthException>()));
  });

  test('syncs supplier and complete purchase history to master idempotently', () async {
    final purchaseId = await purchases.receivePurchase(
      actor: owner,
      supplierId: supplierId,
      invoiceNumber: 'INV-LAN-100',
      idempotencyKey: 'lan-receipt-100',
      lines: [
        PurchaseLineInput(menuItemId: teaId,
          quantityMilli: 7000, unitCostPaise: 1200),
        PurchaseLineInput(menuItemId: coffeeId,
          quantityMilli: 2000, unitCostPaise: 2500),
      ],
    );

    final masterDatabasePath = '${Directory.systemTemp.path}/kushigrand-master-${DateTime.now().microsecondsSinceEpoch}.db';
    final masterDatabase = AppDatabase(databasePath: masterDatabasePath);
    try {
      await masterDatabase.database;
      final masterAuth = AuthRepository(masterDatabase);
      await masterAuth.bootstrapOwner(displayName: 'Master Owner', pin: '4321');
      final masterOwner = await masterAuth.signIn(
        displayName: 'Master Owner', pin: '4321');
      final masterMenu = MenuRepository(masterDatabase);
      final masterTeaId = await masterMenu.saveMenuItem(
        actor: masterOwner, name: 'Tea', sku: 'TEA-001', pricePaise: 10000);
      await masterMenu.saveMenuItem(
        actor: masterOwner, name: 'Coffee', sku: 'COFFEE-001', pricePaise: 15000);
      await StockRepository(masterDatabase).enableTracking(
        actor: masterOwner, menuItemId: masterTeaId,
        openingQuantityMilli: 0, lowStockThresholdMilli: 1000,
        idempotencyKey: 'master-tea-opening');
      final masterCoffeeRowsForStock = await (await masterDatabase.database).query(
        'menu_items', columns: ['id'],
        where: 'sku = ?', whereArgs: ['COFFEE-001']);
      await StockRepository(masterDatabase).enableTracking(
        actor: masterOwner,
        menuItemId: masterCoffeeRowsForStock.single['id'] as String,
        openingQuantityMilli: 0, lowStockThresholdMilli: 1000,
        idempotencyKey: 'master-coffee-opening');
      final terminal = await DeviceRepository(masterDatabase).registerTerminal(
        actor: masterOwner, deviceName: 'Purchase terminal');
      final inbox = SyncInboxRepository(masterDatabase);
      final processor = SyncInboxProcessor(masterDatabase);
      final localDb = await database.database;
      final events = await localDb.query('sync_queue',
        where: "entity_type IN ('supplier', 'purchase')",
        orderBy: "CASE entity_type WHEN 'purchase' THEN 0 ELSE 1 END, created_at_utc_ms ASC");
      expect(events.map((event) => event['entity_type']).toList(),
        ['purchase', 'supplier']);

      // Deliberately deliver the dependent purchase before its supplier.
      for (final event in events) {
        await inbox.receive(
          sourceDeviceId: terminal.deviceId,
          pairingToken: terminal.pairingToken,
          entityType: event['entity_type'] as String,
          entityId: event['entity_id'] as String,
          operation: event['operation'] as String,
          idempotencyKey: event['idempotency_key'] as String,
          payload: Map<String, Object?>.from(
            jsonDecode(event['payload_json'] as String) as Map<String, dynamic>),
        );
      }
      final firstPass = await processor.processReceived();
      expect(firstPass.rejected, 0);
      // The processor retries deferred events after applying their parent,
      // so the supplier and purchase both complete in this processing cycle.
      expect(firstPass.processed, 2);
      final secondPass = await processor.processReceived();
      expect(secondPass.processed, 0);
      expect(secondPass.rejected, 0);

      final masterPurchases = PurchaseRepository(masterDatabase);
      final history = await masterPurchases.getPurchases(actor: masterOwner);
      expect(history, hasLength(1));
      expect(history.single['id'], purchaseId);
      expect(history.single['supplier_name'], 'ABC Distributors');
      expect(history.single['invoice_number'], 'INV-LAN-100');
      expect(history.single['total_cost_paise'], 13400);
      final lines = await masterPurchases.getPurchaseItems(purchaseId, actor: masterOwner);
      expect(lines, hasLength(2));
      final masterCoffeeRows = await (await masterDatabase.database).query(
        'menu_items', columns: ['id'],
        where: 'sku = ?', whereArgs: ['COFFEE-001']);
      final masterCoffeeId = masterCoffeeRows.single['id'];
      expect(lines.map((line) => line['menu_item_id']).toSet(),
        {masterTeaId, masterCoffeeId});
      expect(await (await masterDatabase.database).query('audit_logs',
        where: "action = 'terminal_purchase_synced' AND entity_id = ?",
        whereArgs: [purchaseId]), hasLength(1));

      // Replaying both authenticated events cannot duplicate the purchase.
      for (final event in events) {
        final receipt = await inbox.receive(
          sourceDeviceId: terminal.deviceId,
          pairingToken: terminal.pairingToken,
          entityType: event['entity_type'] as String,
          entityId: event['entity_id'] as String,
          operation: event['operation'] as String,
          idempotencyKey: event['idempotency_key'] as String,
          payload: Map<String, Object?>.from(
            jsonDecode(event['payload_json'] as String) as Map<String, dynamic>),
        );
        expect(receipt.duplicate, isTrue);
      }
      expect(await masterPurchases.getPurchases(actor: masterOwner), hasLength(1));
      expect(await masterPurchases.getPurchaseItems(purchaseId, actor: masterOwner), hasLength(2));
    } finally {
      await masterDatabase.close();
      await databaseFactory.deleteDatabase(masterDatabasePath);
    }
  });

}
