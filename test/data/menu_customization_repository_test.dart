import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:kushigrand_pos/data/app_database.dart';
import 'package:kushigrand_pos/data/restaurant_profile_repository.dart';
import 'package:kushigrand_pos/data/auth_repository.dart';
import 'package:kushigrand_pos/data/menu_customization_repository.dart';
import 'package:kushigrand_pos/data/menu_repository.dart';
import 'package:kushigrand_pos/data/order_repository.dart';

void main() {
  late AppDatabase database;
  late AuthSession owner;
  late MenuRepository menu;
  late MenuCustomizationRepository customization;
  late OrderRepository orders;
  late String itemId;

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
    await RestaurantProfileRepository(database).saveProfile(
      actor: owner,
      restaurantName: 'KushiGrand',
      businessType: 'full_service',
      taxMode: 'exclusive',
      gstin: '29ABCDE1234F1Z5',
      gstTreatment: 'restaurant_5',
      gstSupplyType: 'intra_state',
      enabledOrderTypes: RestaurantProfileRepository.orderTypes.keys.toSet(),
      enabledModules: RestaurantProfileRepository.modules.keys.toSet(),
    );
    menu = MenuRepository(database);
    customization = MenuCustomizationRepository(database);
    orders = OrderRepository(database);
    itemId = await menu.saveMenuItem(
      actor: owner,
      name: 'Paneer Tikka',
      sku: 'PANEER-TIKKA',
      pricePaise: 20000,
      taxRateBasisPoints: 500,
    );
  });

  tearDown(() async => database.close());

  test('creates size and add-on groups and assigns them to a menu item', () async {
    final size = await customization.saveGroup(
      actor: owner, name: 'Size', type: 'variant',
      selectionMin: 1, selectionMax: 1,
    );
    final regular = await customization.saveOption(
      actor: owner, groupId: size, name: 'Regular', priceDeltaPaise: 0,
    );
    final large = await customization.saveOption(
      actor: owner, groupId: size, name: 'Large', priceDeltaPaise: 5000,
    );
    await customization.assignGroup(
      actor: owner, menuItemId: itemId, groupId: size, assigned: true,
    );

    final extras = await customization.saveGroup(
      actor: owner, name: 'Extras', type: 'addon',
      selectionMin: 0, selectionMax: 2,
    );
    final cheese = await customization.saveOption(
      actor: owner, groupId: extras, name: 'Extra cheese', priceDeltaPaise: 2500,
    );
    await customization.saveOption(
      actor: owner, groupId: extras, name: 'Extra paneer', priceDeltaPaise: 4000,
    );
    await customization.assignGroup(
      actor: owner, menuItemId: itemId, groupId: extras, assigned: true,
    );

    expect((await customization.getGroups(actor: owner, menuItemId: itemId)).map((g) => g.id),
      containsAll([size, extras]));
    expect((await customization.getOptions(actor: owner, groupId: size)).map((o) => o.id),
      containsAll([regular, large]));
    expect(await customization.getOptionPriceTotal(actor: owner, optionIds: [large, cheese]), 7500);
    final queued = await (await database.database).query('sync_queue',
      where: "entity_type = 'menu_customization'");
    expect(queued, hasLength(8));
  });

  test('applies modifier pricing, GST and immutable snapshots to orders', () async {
    final size = await customization.saveGroup(
      actor: owner, name: 'Size', type: 'variant',
      selectionMin: 1, selectionMax: 1,
    );
    final large = await customization.saveOption(
      actor: owner, groupId: size, name: 'Large', priceDeltaPaise: 5000,
    );
    await customization.saveOption(
      actor: owner, groupId: size, name: 'Regular', priceDeltaPaise: 0,
    );
    await customization.assignGroup(
      actor: owner, menuItemId: itemId, groupId: size, assigned: true,
    );
    final extras = await customization.saveGroup(
      actor: owner, name: 'Extras', type: 'addon',
      selectionMin: 0, selectionMax: 2,
    );
    final cheese = await customization.saveOption(
      actor: owner, groupId: extras, name: 'Extra cheese', priceDeltaPaise: 2500,
    );
    await customization.assignGroup(
      actor: owner, menuItemId: itemId, groupId: extras, assigned: true,
    );

    final order = await orders.createOrder(
      actor: owner,
      idempotencyKey: 'modifier-order-1',
      orderType: 'takeaway',
      lines: [OrderLineInput(
        menuItemId: itemId,
        quantityMilli: 1000,
        selectedModifierOptionIds: [large, cheese],
        notes: 'Less spicy, no onion',
      )],
    );

    // Base ₹200 + large ₹50 + cheese ₹25 = ₹275; GST 5% = ₹13.75.
    expect(order.totalPaise, 28875);
    final db = await database.database;
    final orderItem = (await db.query('order_items')).single;
    expect(orderItem['unit_price_paise'], 27500);
    expect(orderItem['notes'], 'Less spicy, no onion');
    final snapshots = await db.query('order_item_modifiers',
      where: 'order_item_id = ?', whereArgs: [orderItem['id']]);
    expect(snapshots, hasLength(2));
    final receiptItems = await orders.getOrderItems(order.id, actor: owner);
    expect(receiptItems.single['modifiers'], hasLength(2));
    expect(receiptItems.single['notes'], 'Less spicy, no onion');

    // Catalogue edits must not rewrite the historic order snapshot.
    await customization.saveOption(
      actor: owner, id: large, groupId: size, name: 'Large',
      priceDeltaPaise: 8000,
    );
    expect((await db.query('order_item_modifiers',
      where: 'order_item_id = ?', whereArgs: [orderItem['id']]))
      .map((row) => row['unit_price_delta_paise']), contains(5000));
  });

  test('rejects missing required modifiers and options from unrelated items', () async {
    final size = await customization.saveGroup(
      actor: owner, name: 'Required size', type: 'variant',
      selectionMin: 1, selectionMax: 1,
    );
    await customization.saveOption(
      actor: owner, groupId: size, name: 'Regular',
    );
    await customization.assignGroup(
      actor: owner, menuItemId: itemId, groupId: size, assigned: true,
    );

    await expectLater(
      orders.createOrder(
        actor: owner,
        idempotencyKey: 'missing-size',
        orderType: 'takeaway',
        lines: [OrderLineInput(menuItemId: itemId, quantityMilli: 1000)],
      ),
      throwsA(isA<StateError>()),
    );
  });
}
