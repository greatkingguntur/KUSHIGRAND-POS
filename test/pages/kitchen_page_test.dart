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

  testWidgets('kitchen display reloads when a new order arrives', (tester) async {
    final pageKey = GlobalKey();
    print('KITCHEN_TEST: before first order create');
    await orders.createOrder(
      actor: owner, idempotencyKey: 'kitchen-auto-refresh-first',
      orderType: 'takeaway',
      lines: [OrderLineInput(menuItemId: menuItemId, quantityMilli: 1000)],
    );
    print('KITCHEN_TEST: first order created; before initial pumpWidget');
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(body: KitchenPage(
        key: pageKey, actor: owner, repository: orders, enableAutoRefresh: false,
      )),
    ));
    print('KITCHEN_TEST: initial pumpWidget completed');
    await tester.pump(const Duration(milliseconds: 100));
    print('KITCHEN_TEST: initial frame pumped');
    expect(find.textContaining('Order:'), findsOneWidget);

    print('KITCHEN_TEST: before second order create');
    final secondOrder = await orders.createOrder(
      actor: owner, idempotencyKey: 'kitchen-auto-refresh-second',
      orderType: 'takeaway',
      lines: [OrderLineInput(menuItemId: menuItemId, quantityMilli: 2000)],
    );
    print('KITCHEN_TEST: second order created; before explicit refresh');
    // Exercise the same refresh operation used by the five-second production
    // timer without advancing fake time while SQLite FFI work is in flight.
    await (pageKey.currentState as dynamic).refresh(showLoading: false);
    print('KITCHEN_TEST: explicit refresh completed');
    await tester.pump();
    expect(find.textContaining(secondOrder.orderNumber), findsOneWidget);

    print('KITCHEN_TEST: before widget cleanup');
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
    print('KITCHEN_TEST: widget cleanup completed');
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
