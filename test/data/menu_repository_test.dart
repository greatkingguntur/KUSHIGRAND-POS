import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:kushigrand_pos/data/app_database.dart';
import 'package:kushigrand_pos/data/auth_repository.dart';
import 'package:kushigrand_pos/data/menu_repository.dart';
import 'package:kushigrand_pos/data/menu_catalog_importer.dart';

void main() {
  late AppDatabase database;
  late MenuRepository repository;
  late AuthRepository auth;
  late AuthSession owner;
  late AuthSession cashier;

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
    final cashierId = await auth.createStaff(actor: owner, displayName: 'Cashier',
      pin: '4321', role: 'cashier', permissions: {PosPermission.manageMenu});
    cashier = await auth.signIn(displayName: 'Cashier', pin: '4321');
    expect(cashier.user.id, cashierId);
    expect(cashier.user.role, 'cashier');
    repository = MenuRepository(database);
  });

  tearDown(() async => database.close());

  test('creates and updates categories with case-insensitive uniqueness', () async {
    final id = await repository.saveCategory(actor: owner, name: 'Starters');
    await repository.saveCategory(actor: owner, id: id, name: 'Small Plates', sortOrder: 2);
    expect((await repository.getCategories(actor: owner)).single.name, 'Small Plates');
    await expectLater(repository.saveCategory(actor: owner, name: 'small plates'),
      throwsA(isA<ArgumentError>()));
    final logs = await (await database.database).query('audit_logs', where: 'entity_id = ?', whereArgs: [id]);
    expect(logs.map((e) => e['action']), containsAll(['category_created', 'category_updated']));
  });

  test('persists menu item price in paise and all menu attributes', () async {
    final categoryId = await repository.saveCategory(actor: owner, name: 'Beverages');
    final itemId = await repository.saveMenuItem(actor: owner, categoryId: categoryId,
      name: 'Fresh Lime Soda', description: 'Sweet or salted', pricePaise: 6500,
      taxRateBasisPoints: 500, isVegetarian: true, sku: 'bev-lime-001');
    final item = (await repository.getMenuItems(actor: owner)).single;
    expect(item.id, itemId);
    expect(item.pricePaise, 6500);
    expect(item.taxRateBasisPoints, 500);
    expect(item.isVegetarian, isTrue);
    expect(item.description, 'Sweet or salted');
    expect(item.sku, 'BEV-LIME-001');
  });

  test('normalizes SKU and rejects duplicate or malformed shared item codes', () async {
    final first = await repository.saveMenuItem(actor: owner, name: 'Tea', pricePaise: 1000, sku: 'hot-tea-01');
    expect((await repository.getMenuItems(actor: owner)).single.sku, 'HOT-TEA-01');
    await expectLater(repository.saveMenuItem(actor: owner, name: 'Coffee', pricePaise: 1200, sku: 'HOT-TEA-01'),
      throwsA(isA<ArgumentError>()));
    await expectLater(repository.saveMenuItem(actor: owner, name: 'Coffee', pricePaise: 1200, sku: 'bad code'),
      throwsA(isA<ArgumentError>()));
    await repository.saveMenuItem(actor: owner, id: first, name: 'Tea', pricePaise: 1000, sku: 'HOT-TEA-02');
    expect((await repository.getMenuItems(actor: owner)).single.sku, 'HOT-TEA-02');
  });

  test('rejects blank names, negative prices and inactive categories', () async {
    final categoryId = await repository.saveCategory(actor: owner, name: 'Meals');
    await repository.setCategoryActive(owner, categoryId, false);
    await expectLater(repository.saveMenuItem(actor: owner, name: '  ', pricePaise: 100),
      throwsA(isA<ArgumentError>()));
    await expectLater(repository.saveMenuItem(actor: owner, name: 'Rice', pricePaise: -1),
      throwsA(isA<ArgumentError>()));
    await expectLater(repository.saveMenuItem(actor: owner, categoryId: categoryId,
      name: 'Rice', pricePaise: 100), throwsA(isA<ArgumentError>()));
  });

  test('availability can be changed and deleted items disappear', () async {
    final id = await repository.saveMenuItem(actor: owner, name: 'Tea', pricePaise: 1000);
    await repository.setMenuItemAvailable(owner, id, false);
    expect(await repository.getMenuItems(actor: owner, availableOnly: true), isEmpty);
    expect((await repository.getMenuItems(actor: owner)).single.isAvailable, isFalse);
    await repository.deleteMenuItem(owner, id);
    expect(await repository.getMenuItems(actor: owner), isEmpty);
  });

  test('cashier with menu permission cannot set prices or GST', () async {
    await expectLater(repository.saveMenuItem(actor: cashier, name: 'Tea', pricePaise: 1000),
      throwsA(isA<AuthException>()));
    final itemId = await repository.saveMenuItem(actor: owner, name: 'Tea', pricePaise: 1000);
    await expectLater(repository.saveMenuItem(actor: cashier, id: itemId,
      name: 'Tea Updated', pricePaise: 1000, taxRateBasisPoints: 500),
      throwsA(isA<AuthException>()));
    expect((await repository.getMenuItems(actor: owner)).single.name, 'Tea');
  });

  test('permission changes and account deactivation take effect on existing sessions', () async {
    final itemId = await repository.saveMenuItem(actor: owner, name: 'Tea', pricePaise: 1000);
    final db = await database.database;
    await db.update('user_permissions', {'granted': 0},
      where: 'user_id = ? AND permission = ?', whereArgs: [cashier.user.id, PosPermission.manageMenu.name]);
    await expectLater(repository.setMenuItemAvailable(cashier, itemId, false),
      throwsA(isA<AuthException>()));
    await db.update('user_permissions', {'granted': 1},
      where: 'user_id = ? AND permission = ?', whereArgs: [cashier.user.id, PosPermission.manageMenu.name]);
    await db.update('users', {'is_active': 0}, where: 'id = ?', whereArgs: [cashier.user.id]);
    await expectLater(repository.setMenuItemAvailable(cashier, itemId, false),
      throwsA(isA<AuthException>()));
  });

  test('deletion requires explicit delete permission and successful writes are audited', () async {
    final id = await repository.saveMenuItem(actor: owner, name: 'Tea', pricePaise: 1000);
    await expectLater(repository.deleteMenuItem(cashier, id), throwsA(isA<AuthException>()));
    await repository.setMenuItemAvailable(cashier, id, false);
    final logs = await (await database.database).query('audit_logs',
      where: 'entity_id = ?', whereArgs: [id]);
    expect(logs.map((e) => e['action']), contains('menu_item_disabled'));
    expect(logs.map((e) => e['action']), isNot(contains('menu_item_deleted')));
  });

  test('catalog import is denied without manageMenu and leaves database unchanged', () async {
    final staffId = await auth.createStaff(actor: owner, displayName: 'Read Only',
      pin: '9876', role: 'cashier');
    final readOnly = await auth.signIn(displayName: 'Read Only', pin: '9876');
    expect(readOnly.user.id, staffId);
    await expectLater(MenuCatalogImporter(database).importReadableItems(actor: readOnly),
      throwsA(isA<AuthException>()));
    final db = await database.database;
    expect(await db.query('menu_items'), isEmpty);
    expect(await db.query('categories'), isEmpty);
    expect(await db.query('audit_logs', where: 'action = ?', whereArgs: ['menu_catalog_imported']), isEmpty);
  });

  test('catalog import rejects a staff session after account deactivation', () async {
    await auth.setStaffActive(actor: owner, userId: cashier.user.id, active: false);
    await expectLater(MenuCatalogImporter(database).importReadableItems(actor: cashier),
      throwsA(isA<AuthException>()));
    final db = await database.database;
    expect(await db.query('menu_items'), isEmpty);
    expect(await db.query('categories'), isEmpty);
  });

  test('imports readable printed menu items idempotently and flags review', () async {
    final importer = MenuCatalogImporter(database);
    final firstCount = await importer.importReadableItems(actor: owner);
    final secondCount = await importer.importReadableItems(actor: owner);
    expect(firstCount, kushiGrandCatalog.length);
    expect(secondCount, 0);
    final db = await database.database;
    final items = await db.query('menu_items');
    expect(items.length, kushiGrandCatalog.length);
    final idli = items.singleWhere((item) => item['id'] == 'kg-tiffin-idli');
    expect(idli['price_paise'], 1000);
    expect(idli['source_page'], 1);
    expect(idli['needs_review'], 1);
    expect((await repository.getMenuItems(actor: owner)), isEmpty);
    expect((await repository.getItemsNeedingReview(actor: owner)).length, kushiGrandCatalog.length);
    final importLogs = await db.query('audit_logs', where: 'action = ?', whereArgs: ['menu_catalog_imported']);
    expect(importLogs.length, 2);
  });

  test('category deactivation retains its menu items', () async {
    final categoryId = await repository.saveCategory(actor: owner, name: 'Desserts');
    await repository.saveMenuItem(actor: owner, categoryId: categoryId,
      name: 'Gulab Jamun', pricePaise: 4000);
    await repository.setCategoryActive(owner, categoryId, false);
    final items = await repository.getMenuItems(actor: owner);
    expect(items.single.categoryId, categoryId);
    expect(await repository.getCategories(actor: owner, activeOnly: true), isEmpty);
  });

  test('approval requires approval and price permissions and clears review flag', () async {
    final db = await database.database;
    final importer = MenuCatalogImporter(database);
    await importer.importReadableItems(actor: owner);
    final review = (await repository.getItemsNeedingReview(actor: owner)).first;
    await expectLater(repository.approveMenuItem(actor: cashier, id: review.id,
      pricePaise: review.pricePaise, taxRateBasisPoints: 500), throwsA(isA<AuthException>()));
    // Staff creation stores a complete grant/deny snapshot. Update the two
    // existing rows rather than inserting duplicate permission keys.
    await db.update('user_permissions', {
      'granted': 1,
      'updated_at_utc_ms': DateTime.now().millisecondsSinceEpoch,
    }, where: 'user_id = ? AND permission = ?', whereArgs: [
      cashier.user.id, PosPermission.approveMenuItems.name,
    ]);
    await db.update('user_permissions', {
      'granted': 1,
      'updated_at_utc_ms': DateTime.now().millisecondsSinceEpoch,
    }, where: 'user_id = ? AND permission = ?', whereArgs: [
      cashier.user.id, PosPermission.managePricesAndTax.name,
    ]);
    await repository.approveMenuItem(actor: cashier, id: review.id,
      pricePaise: review.pricePaise, taxRateBasisPoints: 500);
    expect((await repository.getMenuItems(actor: owner)).length, 1);
    final logs = await db.query('audit_logs', where: 'entity_id = ?', whereArgs: [review.id]);
    expect(logs.single['action'], 'menu_item_approved');
  });

  test('stores secure menu photo URLs and rejects insecure photo URLs', () async {
    final id = await repository.saveMenuItem(
      actor: owner,
      name: 'Masala Dosa',
      pricePaise: 8500,
      imageUrl: 'https://cdn.example.test/masala-dosa.jpg',
    );
    final item = (await repository.getMenuItems(actor: owner))
        .singleWhere((value) => value.id == id);
    expect(item.imageUrl, 'https://cdn.example.test/masala-dosa.jpg');

    await expectLater(
      repository.saveMenuItem(
        actor: owner,
        name: 'Unsafe photo',
        pricePaise: 1000,
        imageUrl: 'http://example.test/photo.jpg',
      ),
      throwsA(isA<ArgumentError>()),
    );
  });

}
