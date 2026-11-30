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
      pricePaise: 12000, taxRateBasisPoints: 500, sku: 'HOT-TEA-001');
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
    var rows = await ingredients.getIngredients();
    expect(rows.singleWhere((r) => r['id'] == tea)['stock_quantity_milli'], 980000);
    expect(rows.singleWhere((r) => r['id'] == milk)['stock_quantity_milli'], 4700000);
    final db = await database.database;
    expect(await db.query('ingredient_movements',
      where: "reference_id = ? AND movement_type = 'recipe_sale'", whereArgs: [order.id]), hasLength(2));

    await orders.cancelOrder(actor: owner, orderId: order.id);
    await orders.cancelOrder(actor: owner, orderId: order.id);
    rows = await ingredients.getIngredients();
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
    expect(await orders.getOrders(), isEmpty);
    expect((await ingredients.getIngredients()).single['stock_quantity_milli'], 1000);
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
    expect(await db.query('audit_logs',
      where: "entity_type = 'ingredient' AND entity_id = ? AND action = 'ingredient_restocked'",
      whereArgs: [flour]), hasLength(1));
  });

  test('ingredient units are immutable after creation', () async {
    final flour = await ingredients.saveIngredient(actor: owner, name: 'Flour',
      unitCode: 'g', openingStockMilli: 100000, lowStockThresholdMilli: 10000);

    await expectLater(ingredients.saveIngredient(actor: owner, id: flour,
      name: 'Flour', unitCode: 'ml', openingStockMilli: 0,
      lowStockThresholdMilli: 10000), throwsA(isA<StateError>()));

    final row = (await ingredients.getIngredients()).single;
    expect(row['unit_code'], 'g');
    expect(row['stock_quantity_milli'], 100000);
  });

  test('ingredient activation changes are queued for master synchronization', () async {
    final sugar = await ingredients.saveIngredient(actor: owner, name: 'Sugar',
      unitCode: 'g', openingStockMilli: 50000, lowStockThresholdMilli: 5000);
    final db = await database.database;
    final before = await db.query('sync_queue',
      where: "entity_type = 'ingredient' AND entity_id = ?",
      whereArgs: [sugar]);

    await ingredients.setIngredientActive(
      actor: owner, ingredientId: sugar, active: false);

    final after = await db.query('sync_queue',
      where: "entity_type = 'ingredient' AND entity_id = ?",
      whereArgs: [sugar], orderBy: 'created_at_utc_ms DESC');
    expect(after.length, before.length + 1);
    final payload = jsonDecode(after.first['payload_json'] as String) as Map<String, dynamic>;
    expect(payload['id'], sugar);
    expect(payload['unit_code'], 'g');
    expect(payload['is_active'], isFalse);
    expect(payload['low_stock_threshold_milli'], 5000);
    expect((await ingredients.getIngredients()).any((row) => row['id'] == sugar), isFalse);
  });

  test('master-local ingredient and recipe edits are published to the master feed', () async {
    final flour = await ingredients.saveIngredient(actor: owner, name: 'Flour',
      unitCode: 'g', openingStockMilli: 100000, lowStockThresholdMilli: 10000);
    await ingredients.adjustIngredientStock(actor: owner,
      ingredientId: flour, quantityDeltaMilli: 5000,
      reason: 'Master restock', idempotencyKey: 'master-flour-restock');
    // Keep the flour in the historical change feed, but remove it from the
    // current recipe before deactivation (ingredients used by recipes are protected).
    final rice = await ingredients.saveIngredient(actor: owner, name: 'Rice',
      unitCode: 'g', openingStockMilli: 0, lowStockThresholdMilli: 10000);
    await ingredients.saveRecipe(actor: owner, menuItemId: menuItemId, components: [
      RecipeComponentInput(ingredientId: rice, quantityPerMenuUnitMilli: 1000),
    ]);
    await ingredients.setIngredientActive(
      actor: owner, ingredientId: flour, active: false);

    final db = await database.database;
    final changes = await db.query('master_change_log',
      orderBy: 'sequence ASC');
    expect(changes.map((row) => row['entity_type']).toList(),
      ['ingredient', 'ingredient_movement', 'ingredient_movement',
        'ingredient', 'recipe', 'ingredient']);
    expect(changes.every((row) => row['source_device_id'] == 'master-local'), isTrue);
    expect(changes.map((row) => row['sequence']).toList(), [1, 2, 3, 4, 5, 6]);
    final recipe = jsonDecode(changes[4]['payload_json'] as String) as Map<String, dynamic>;
    expect(recipe['sku'], 'HOT-TEA-001');
    final movement = jsonDecode(changes[2]['payload_json'] as String) as Map<String, dynamic>;
    expect(movement['idempotency_key'], 'master-flour-restock');
    final inactive = jsonDecode(changes[5]['payload_json'] as String) as Map<String, dynamic>;
    expect(inactive['is_active'], isFalse);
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
    expect(await ingredients.getRecipe(menuItemId), isEmpty);
  });
}
