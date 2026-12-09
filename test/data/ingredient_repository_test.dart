import 'dart:convert';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:kushigrand_pos/data/app_database.dart';
import 'package:kushigrand_pos/data/auth_repository.dart';
import 'package:kushigrand_pos/data/ingredient_repository.dart';
import 'package:kushigrand_pos/data/menu_repository.dart';
import 'package:kushigrand_pos/data/order_repository.dart';

void main() {
  late AppDatabase database;
  late AuthRepository auth;
  late AuthSession owner;
  late MenuRepository menu;
  late IngredientRepository ingredients;
  late OrderRepository orders;
  late String menuItemId;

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
    menu = MenuRepository(database);
    ingredients = IngredientRepository(database);
    orders = OrderRepository(database);
    menuItemId = await menu.saveMenuItem(actor: owner, name: 'Masala Tea',
      pricePaise: 12000, taxRateBasisPoints: 500);
  });

  tearDown(() async => database.close());

  test('recipe sale deducts ingredient quantities and unpaid cancellation restores once', () async {
    final tea = await ingredients.saveIngredient(actor: owner, name: 'Tea powder',
      unitCode: 'g', openingStockMilli: 1000000, lowStockThresholdMilli: 100000);
    final milk = await ingredients.saveIngredient(actor: owner, name: 'Milk',
      unitCode: 'ml', openingStockMilli: 5000000, lowStockThresholdMilli: 500000);
    await ingredients.saveRecipe(actor: owner, menuItemId: menuItemId, components: [
      RecipeComponentInput(ingredientId: tea, quantityPerMenuUnitMilli: 10000),
      RecipeComponentInput(ingredientId: milk, quantityPerMenuUnitMilli: 150000),
    ]);

    final order = await orders.createOrder(actor: owner, idempotencyKey: 'recipe-order-1',
      orderType: 'takeaway', lines: [OrderLineInput(menuItemId: menuItemId, quantityMilli: 2000)]);
    var rows = await ingredients.getIngredients(actor: owner);
    expect(rows.singleWhere((r) => r['id'] == tea)['stock_quantity_milli'], 980000);
    expect(rows.singleWhere((r) => r['id'] == milk)['stock_quantity_milli'], 4700000);
    final db = await database.database;
    expect(await db.query('ingredient_movements',
      where: "reference_id = ? AND movement_type = 'recipe_sale'", whereArgs: [order.id]), hasLength(2));

    await orders.cancelOrder(actor: owner, orderId: order.id);
    await orders.cancelOrder(actor: owner, orderId: order.id);
    rows = await ingredients.getIngredients(actor: owner);
    expect(rows.singleWhere((r) => r['id'] == tea)['stock_quantity_milli'], 1000000);
    expect(rows.singleWhere((r) => r['id'] == milk)['stock_quantity_milli'], 5000000);
    expect(await db.query('ingredient_movements',
      where: "reference_id = ? AND movement_type = 'recipe_sale_void'", whereArgs: [order.id]), hasLength(2));
  });

  test('insufficient ingredient stock rolls back order and every ingredient movement', () async {
    final spice = await ingredients.saveIngredient(actor: owner, name: 'Cardamom',
      unitCode: 'g', openingStockMilli: 1000, lowStockThresholdMilli: 0);
    await ingredients.saveRecipe(actor: owner, menuItemId: menuItemId, components: [
      RecipeComponentInput(ingredientId: spice, quantityPerMenuUnitMilli: 2000),
    ]);

    await expectLater(orders.createOrder(actor: owner, idempotencyKey: 'recipe-short-stock',
      orderType: 'takeaway', lines: [OrderLineInput(menuItemId: menuItemId, quantityMilli: 1000)]),
      throwsA(isA<StateError>()));
    expect(await orders.getOrders(actor: owner), isEmpty);
    expect((await ingredients.getIngredients(actor: owner)).single['stock_quantity_milli'], 1000);
    final db = await database.database;
    expect(await db.query('ingredient_movements',
      where: "movement_type = 'recipe_sale'"), isEmpty);
  });

  test('ingredient restock and waste adjustments are idempotent and audited', () async {
    final flour = await ingredients.saveIngredient(actor: owner, name: 'Flour',
      unitCode: 'g', openingStockMilli: 100000, lowStockThresholdMilli: 10000);
    final first = await ingredients.adjustIngredientStock(actor: owner,
      ingredientId: flour, quantityDeltaMilli: 50000,
      reason: 'Supplier delivery', idempotencyKey: 'flour-restock-1');
    expect(first, 150000);
    final retry = await ingredients.adjustIngredientStock(actor: owner,
      ingredientId: flour, quantityDeltaMilli: 50000,
      reason: 'Supplier delivery', idempotencyKey: 'flour-restock-1');
    expect(retry, 150000);
    await expectLater(ingredients.adjustIngredientStock(actor: owner,
      ingredientId: flour, quantityDeltaMilli: 50000,
      reason: 'Different delivery', idempotencyKey: 'flour-restock-1'),
      throwsA(isA<StateError>()));
    final afterWaste = await ingredients.adjustIngredientStock(actor: owner,
      ingredientId: flour, quantityDeltaMilli: -10000,
      reason: 'Spillage', idempotencyKey: 'flour-waste-1');
    expect(afterWaste, 140000);
    await expectLater(ingredients.adjustIngredientStock(actor: owner,
      ingredientId: flour, quantityDeltaMilli: -200000,
      reason: 'Invalid waste', idempotencyKey: 'flour-waste-2'),
      throwsA(isA<StateError>()));
    final db = await database.database;
    expect(await db.query('ingredient_movements',
      where: 'ingredient_id = ?', whereArgs: [flour]), hasLength(3));
    final queued = await db.query('sync_queue',
      where: "entity_type = 'ingredient_movement'");
    expect(queued, hasLength(2));
    final queuedByKey = {for (final row in queued)
      row['idempotency_key']: jsonDecode(row['payload_json'] as String)};
    expect(queuedByKey['ingredient:flour-restock-1']['movement_type'], 'restock');
    expect(queuedByKey['ingredient:flour-waste-1']['movement_type'], 'adjustment');
    expect(await db.query('audit_logs',
      where: "entity_type = 'ingredient' AND entity_id = ? AND action = 'ingredient_restocked'",
      whereArgs: [flour]), hasLength(1));
  });

  test('blocks staff without inventory permission from reading ingredients and recipes', () async {
    final spice = await ingredients.saveIngredient(actor: owner, name: 'Private spice',
      unitCode: 'g', openingStockMilli: 5000, lowStockThresholdMilli: 1000);
    await ingredients.saveRecipe(actor: owner, menuItemId: menuItemId, components: [
      RecipeComponentInput(ingredientId: spice, quantityPerMenuUnitMilli: 100),
    ]);
    await auth.createStaff(actor: owner, displayName: 'Ingredient Server',
      pin: '6790', role: 'server');
    final server = await auth.signIn(displayName: 'Ingredient Server', pin: '6790');
    await expectLater(ingredients.getIngredients(actor: server),
      throwsA(isA<AuthException>()));
    await expectLater(ingredients.getRecipe(menuItemId, actor: server),
      throwsA(isA<AuthException>()));
  });

  test('recipe requires active unique ingredients and positive quantities', () async {
    final salt = await ingredients.saveIngredient(actor: owner, name: 'Salt',
      unitCode: 'g', openingStockMilli: 50000, lowStockThresholdMilli: 1000);
    await expectLater(ingredients.saveRecipe(actor: owner, menuItemId: menuItemId,
      components: [
        RecipeComponentInput(ingredientId: salt, quantityPerMenuUnitMilli: 100),
        RecipeComponentInput(ingredientId: salt, quantityPerMenuUnitMilli: 200),
      ]), throwsA(isA<ArgumentError>()));
    await expectLater(ingredients.saveRecipe(actor: owner, menuItemId: menuItemId,
      components: [RecipeComponentInput(ingredientId: salt, quantityPerMenuUnitMilli: 0)]),
      throwsA(isA<ArgumentError>()));
    expect(await ingredients.getRecipe(menuItemId, actor: owner), isEmpty);
  });
}
