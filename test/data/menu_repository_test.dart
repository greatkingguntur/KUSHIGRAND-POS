import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:kushigrand_pos/data/app_database.dart';
import 'package:kushigrand_pos/data/menu_repository.dart';
import 'package:kushigrand_pos/data/menu_catalog_importer.dart';

void main() {
  late AppDatabase database;
  late MenuRepository repository;

  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  setUp(() async {
    database = AppDatabase(databasePath: inMemoryDatabasePath);
    await database.database;
    repository = MenuRepository(database);
  });

  tearDown(() async => database.close());

  test('creates and updates categories with case-insensitive uniqueness', () async {
    final id = await repository.saveCategory(name: 'Starters');
    await repository.saveCategory(id: id, name: 'Small Plates', sortOrder: 2);
    expect((await repository.getCategories()).single.name, 'Small Plates');

    await expectLater(
      repository.saveCategory(name: 'small plates'),
      throwsA(isA<ArgumentError>()),
    );
  });

  test('persists menu item price in paise and all menu attributes', () async {
    final categoryId = await repository.saveCategory(name: 'Beverages');
    final itemId = await repository.saveMenuItem(
      categoryId: categoryId,
      name: 'Fresh Lime Soda',
      description: 'Sweet or salted',
      pricePaise: 6500,
      taxRateBasisPoints: 500,
      isVegetarian: true,
    );

    final item = (await repository.getMenuItems()).single;
    expect(item.id, itemId);
    expect(item.pricePaise, 6500);
    expect(item.taxRateBasisPoints, 500);
    expect(item.isVegetarian, isTrue);
    expect(item.description, 'Sweet or salted');
  });

  test('rejects blank names, negative prices and inactive categories', () async {
    final categoryId = await repository.saveCategory(name: 'Meals');
    await repository.setCategoryActive(categoryId, false);

    await expectLater(
      repository.saveMenuItem(name: '  ', pricePaise: 100),
      throwsA(isA<ArgumentError>()),
    );
    await expectLater(
      repository.saveMenuItem(name: 'Rice', pricePaise: -1),
      throwsA(isA<ArgumentError>()),
    );
    await expectLater(
      repository.saveMenuItem(
        categoryId: categoryId,
        name: 'Rice',
        pricePaise: 100,
      ),
      throwsA(isA<ArgumentError>()),
    );
  });

  test('availability can be changed and deleted items disappear', () async {
    final id = await repository.saveMenuItem(name: 'Tea', pricePaise: 1000);
    await repository.setMenuItemAvailable(id, false);
    expect(await repository.getMenuItems(availableOnly: true), isEmpty);
    expect((await repository.getMenuItems()).single.isAvailable, isFalse);

    await repository.deleteMenuItem(id);
    expect(await repository.getMenuItems(), isEmpty);
  });

  test('imports readable printed menu items idempotently and flags review', () async {
    final importer = MenuCatalogImporter(database);
    final firstCount = await importer.importReadableItems();
    final secondCount = await importer.importReadableItems();

    expect(firstCount, kushiGrandCatalog.length);
    expect(secondCount, 0);
    final items = await repository.getMenuItems();
    expect(items.length, kushiGrandCatalog.length);

    final idli = items.singleWhere((item) => item.id == 'kg-tiffin-idli');
    expect(idli.pricePaise, 1000);
    expect(idli.sourcePage, 1);
    expect(idli.needsReview, isTrue);
    expect(idli.categoryId, isNotNull);
    expect((await repository.getCategories()).map((c) => c.name),
        containsAll(['Tiffins', 'Beverages', 'Mocktails']));
  });

  test('category deactivation retains its menu items', () async {
    final categoryId = await repository.saveCategory(name: 'Desserts');
    await repository.saveMenuItem(
      categoryId: categoryId,
      name: 'Gulab Jamun',
      pricePaise: 4000,
    );
    await repository.setCategoryActive(categoryId, false);

    final items = await repository.getMenuItems();
    expect(items.single.categoryId, categoryId);
    expect((await repository.getCategories(activeOnly: true)), isEmpty);
  });
}
