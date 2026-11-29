import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:kushigrand_pos/data/app_database.dart';
import 'package:kushigrand_pos/data/menu_catalog_importer.dart';
import 'package:kushigrand_pos/data/auth_repository.dart';

void main() {
  late AppDatabase database;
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
  });

  tearDown(() async => database.close());

  test('imports all transcribed entries once and is safe to repeat', () async {
    final importer = MenuCatalogImporter(database);

    final firstCount = await importer.importReadableItems(actor: owner);
    final secondCount = await importer.importReadableItems(actor: owner);

    final db = await database.database;
    final rows = await db.query('menu_items');
    final reviewRows = await db.query(
      'menu_items',
      columns: ['id'],
      where: 'needs_review = 1',
    );
    final sourcePages = await db.rawQuery(
      'SELECT COUNT(DISTINCT source_page) AS page_count FROM menu_items',
    );

    expect(kushiGrandCatalog.length, 174 + 159);
    expect(firstCount, 174 + 159);
    expect(secondCount, 0);
    expect(rows, hasLength(174 + 159));
    expect(reviewRows, hasLength(174 + 159));
    expect(sourcePages.single['page_count'], 7);
  });

  test('stores exact printed rupee prices as integer paise', () async {
    await MenuCatalogImporter(database).importReadableItems(actor: owner);

    final db = await database.database;
    final rows = await db.query(
      'menu_items',
      columns: ['price_paise'],
      where: 'id = ?',
      whereArgs: ['kg-tiffin-idli'],
    );

    expect(rows.single['price_paise'], 1000);
  });
}
