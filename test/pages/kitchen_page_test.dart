// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:kushigrand_pos/data/app_database.dart';
import 'package:kushigrand_pos/data/auth_repository.dart';
import 'package:kushigrand_pos/data/menu_repository.dart';
import 'package:kushigrand_pos/data/order_repository.dart';
import 'package:kushigrand_pos/pages/kitchen_page.dart';

void main() {
  late AppDatabase database;
  late AuthSession owner;
  late OrderRepository orders;
  late String menuItemId;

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
    menuItemId = await MenuRepository(database).saveMenuItem(
      actor: owner, name: 'Tea', sku: 'TEA-001',
      pricePaise: 1000, taxRateBasisPoints: 0, isVegetarian: true,
    );
    orders = OrderRepository(database);
  });

  tearDown(() async => database.close());

  testWidgets('kitchen display refreshes automatically when a new order arrives', (tester) async {
    // Keep both KOT cards in the viewport; this test is about refresh, not
    // ListView scrolling or lazy-child construction.
    tester.view.physicalSize = const Size(1200, 2400);
    tester.view.devicePixelRatio = 1;
    await orders.createOrder(
      actor: owner, idempotencyKey: 'kitchen-auto-refresh-first',
      orderType: 'takeaway',
      lines: [OrderLineInput(menuItemId: menuItemId, quantityMilli: 1000)],
    );
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(body: KitchenPage(actor: owner, repository: orders)),
    ));
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.textContaining('Order:'), findsOneWidget);

    final secondOrder = await orders.createOrder(
      actor: owner, idempotencyKey: 'kitchen-auto-refresh-second',
      orderType: 'takeaway',
      lines: [OrderLineInput(menuItemId: menuItemId, quantityMilli: 2000)],
    );
    await tester.pump(const Duration(seconds: 5));
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.textContaining(secondOrder.orderNumber), findsOneWidget);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
    tester.view.resetPhysicalSize();
    tester.view.resetDevicePixelRatio();
  });

  testWidgets('kitchen display shows elapsed preparation time and target', (tester) async {
    await orders.createOrder(
      actor: owner, idempotencyKey: 'kitchen-prep-time',
      orderType: 'takeaway',
      lines: [OrderLineInput(menuItemId: menuItemId, quantityMilli: 1000)],
    );
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(body: KitchenPage(actor: owner, repository: orders)),
    ));
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.textContaining('Prep '), findsOneWidget);
    expect(find.textContaining('target'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
  });
}
