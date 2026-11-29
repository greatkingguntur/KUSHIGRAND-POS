import 'package:sqflite/sqflite.dart';

import 'app_database.dart';

class MenuCatalogEntry {
  const MenuCatalogEntry({
    required this.id,
    required this.category,
    required this.name,
    required this.priceRupees,
    required this.sourcePage,
    this.vegetarian = true,
    this.needsReview = false,
  });

  final String id;
  final String category;
  final String name;
  final int priceRupees;
  final int sourcePage;
  final bool vegetarian;
  final bool needsReview;
}

/// Transcribed only where both item name and printed price are legible.
/// GST is not printed on the supplied menu; imported rows are therefore
/// marked for tax review before production billing.
const kushiGrandCatalog = <MenuCatalogEntry>[
  MenuCatalogEntry(id:'kg-tiffin-idli',category:'Tiffins',name:'Idli',priceRupees:10,sourcePage:1),
  MenuCatalogEntry(id:'kg-tiffin-poori',category:'Tiffins',name:'Poori (1)',priceRupees:20,sourcePage:1),
  MenuCatalogEntry(id:'kg-tiffin-vada',category:'Tiffins',name:'Vada (1)',priceRupees:20,sourcePage:1),
  MenuCatalogEntry(id:'kg-tiffin-upma',category:'Tiffins',name:'Upma',priceRupees:30,sourcePage:1),
  MenuCatalogEntry(id:'kg-tiffin-pongal',category:'Tiffins',name:'Hot Pongal',priceRupees:30,sourcePage:1),
  MenuCatalogEntry(id:'kg-tiffin-sambar-idli',category:'Tiffins',name:'Sambar Idli (3)',priceRupees:40,sourcePage:1),
  MenuCatalogEntry(id:'kg-tiffin-mysore-bonda',category:'Tiffins',name:'Mysore Bonda (4)',priceRupees:40,sourcePage:1),
  MenuCatalogEntry(id:'kg-tiffin-sambar-vada',category:'Tiffins',name:'Sambar Vada (2)',priceRupees:50,sourcePage:1),
  MenuCatalogEntry(id:'kg-tiffin-curd-vada',category:'Tiffins',name:'Curd Vada (2)',priceRupees:60,sourcePage:1),
  MenuCatalogEntry(id:'kg-tiffin-ghee-karam-idli',category:'Tiffins',name:'Ghee Karam Idli',priceRupees:60,sourcePage:1),
  MenuCatalogEntry(id:'kg-tiffin-plain-dosa',category:'Tiffins',name:'Plain Dosa',priceRupees:40,sourcePage:1),
  MenuCatalogEntry(id:'kg-tiffin-plain-pesara',category:'Tiffins',name:'Plain Pesara',priceRupees:45,sourcePage:1),
  MenuCatalogEntry(id:'kg-tiffin-onion-pesara',category:'Tiffins',name:'Onion Pesara',priceRupees:55,sourcePage:1),
  MenuCatalogEntry(id:'kg-tiffin-pesara-upma',category:'Tiffins',name:'Pesara Upma',priceRupees:65,sourcePage:1),
  MenuCatalogEntry(id:'kg-tiffin-onion-minapa',category:'Tiffins',name:'Onion Minapa',priceRupees:55,sourcePage:1),
  MenuCatalogEntry(id:'kg-tiffin-masala-dosa',category:'Tiffins',name:'Masala Dosa',priceRupees:55,sourcePage:1),
  MenuCatalogEntry(id:'kg-tiffin-rava-dosa',category:'Tiffins',name:'Rava Dosa',priceRupees:50,sourcePage:1),
  MenuCatalogEntry(id:'kg-tiffin-onion-rava-dosa',category:'Tiffins',name:'Onion Rava Dosa',priceRupees:55,sourcePage:1),
  MenuCatalogEntry(id:'kg-tiffin-uthappam',category:'Tiffins',name:'Uthappam',priceRupees:60,sourcePage:1),
  MenuCatalogEntry(id:'kg-tiffin-set-dosa',category:'Tiffins',name:'Set Dosa',priceRupees:60,sourcePage:1),
  MenuCatalogEntry(id:'kg-tiffin-ghee-karam-podi-dosa',category:'Tiffins',name:'Ghee Karam Podi Dosa',priceRupees:80,sourcePage:1),
  MenuCatalogEntry(id:'kg-tiffin-70mm-dosa',category:'Tiffins',name:'70MM Dosa',priceRupees:80,sourcePage:1),
  MenuCatalogEntry(id:'kg-tiffin-paneer-dosa',category:'Tiffins',name:'Paneer Dosa',priceRupees:100,sourcePage:1),
  MenuCatalogEntry(id:'kg-tiffin-mushroom-dosa',category:'Tiffins',name:'Mushroom Dosa',priceRupees:100,sourcePage:1),

  MenuCatalogEntry(id:'kg-bev-tea',category:'Beverages',name:'Tea',priceRupees:10,sourcePage:1),
  MenuCatalogEntry(id:'kg-bev-coffee',category:'Beverages',name:'Coffee',priceRupees:20,sourcePage:1),
  MenuCatalogEntry(id:'kg-bev-ginger-tea',category:'Beverages',name:'Ginger Tea',priceRupees:15,sourcePage:1),
  MenuCatalogEntry(id:'kg-bev-lemon-tea',category:'Beverages',name:'Lemon Tea',priceRupees:15,sourcePage:1),
  MenuCatalogEntry(id:'kg-bev-elachi-tea',category:'Beverages',name:'Elachi Tea',priceRupees:15,sourcePage:1),
  MenuCatalogEntry(id:'kg-bev-masala-tea',category:'Beverages',name:'Masala Tea',priceRupees:15,sourcePage:1),
  MenuCatalogEntry(id:'kg-bev-boost',category:'Beverages',name:'Boost',priceRupees:30,sourcePage:1),
  MenuCatalogEntry(id:'kg-bev-horlicks',category:'Beverages',name:'Horlicks',priceRupees:30,sourcePage:1),
  MenuCatalogEntry(id:'kg-bev-bournvita',category:'Beverages',name:'Bournvita',priceRupees:30,sourcePage:1),

  MenuCatalogEntry(id:'kg-mocktail-virgin-mojito',category:'Mocktails',name:'Virgin Mojito',priceRupees:129,sourcePage:8),
  MenuCatalogEntry(id:'kg-mocktail-sunrise',category:'Mocktails',name:'Mocktail Sun Rise',priceRupees:159,sourcePage:8),
  MenuCatalogEntry(id:'kg-mocktail-peach-bull',category:'Mocktails',name:'Peach Bull',priceRupees:179,sourcePage:8),
  MenuCatalogEntry(id:'kg-mocktail-fruit-punch',category:'Mocktails',name:'Fruit Punch',priceRupees:159,sourcePage:8),
  MenuCatalogEntry(id:'kg-mocktail-pina-colada',category:'Mocktails',name:'Pina Colada',priceRupees:159,sourcePage:8),
  MenuCatalogEntry(id:'kg-mocktail-blue-lagoon',category:'Mocktails',name:'Blue Lagoon',priceRupees:129,sourcePage:8),
  MenuCatalogEntry(id:'kg-mocktail-watermelon-mojito',category:'Mocktails',name:'Watermelon Mojito',priceRupees:149,sourcePage:8),
  MenuCatalogEntry(id:'kg-mocktail-cold-coffee',category:'Mocktails',name:'Cold Coffee',priceRupees:129,sourcePage:8),
  MenuCatalogEntry(id:'kg-mocktail-lemon-ice-tea',category:'Mocktails',name:'Lemon Ice Tea',priceRupees:109,sourcePage:8),
  MenuCatalogEntry(id:'kg-mocktail-milk-shake',category:'Mocktails',name:'Milk Shake',priceRupees:139,sourcePage:8),
  MenuCatalogEntry(id:'kg-mocktail-smoothie',category:'Mocktails',name:'Smoothie',priceRupees:159,sourcePage:8),

  MenuCatalogEntry(id:'kg-juice-fresh-juice',category:'Fresh Juice & Drinks',name:'Fresh Juice (as per guest demand)',priceRupees:149,sourcePage:9),
  MenuCatalogEntry(id:'kg-juice-twisted-orange',category:'Fresh Juice & Drinks',name:'Twisted Orange',priceRupees:159,sourcePage:9),
  MenuCatalogEntry(id:'kg-juice-salted-pineapple',category:'Fresh Juice & Drinks',name:'Salted Pineapple',priceRupees:159,sourcePage:9),
  MenuCatalogEntry(id:'kg-juice-banana-caramel',category:'Fresh Juice & Drinks',name:'Banana Caramel',priceRupees:159,sourcePage:9),
  MenuCatalogEntry(id:'kg-juice-peach-go-in-beach',category:'Fresh Juice & Drinks',name:'Peach Go in Beach',priceRupees:179,sourcePage:9),
  MenuCatalogEntry(id:'kg-juice-lemon-soda',category:'Fresh Juice & Drinks',name:'Lemon Soda',priceRupees:79,sourcePage:9),
  MenuCatalogEntry(id:'kg-juice-lemonade',category:'Fresh Juice & Drinks',name:'Lemonade',priceRupees:49,sourcePage:9),
  MenuCatalogEntry(id:'kg-juice-masala-soda-coke',category:'Fresh Juice & Drinks',name:'Masala Soda / Masala Coke',priceRupees:79,sourcePage:9),
  MenuCatalogEntry(id:'kg-juice-buttermilk',category:'Fresh Juice & Drinks',name:'Butter Milk',priceRupees:79,sourcePage:9),
  MenuCatalogEntry(id:'kg-juice-soft-drinks',category:'Fresh Juice & Drinks',name:'Soft Drinks',priceRupees:69,sourcePage:9),

  MenuCatalogEntry(id:'kg-rice-white-rasam',category:'Rice & Curd',name:'White Rice With Rasam',priceRupees:99,sourcePage:3),
  MenuCatalogEntry(id:'kg-rice-curd-rice',category:'Rice & Curd',name:'Curd Rice',priceRupees:149,sourcePage:3),
  MenuCatalogEntry(id:'kg-rice-special-curd-rice',category:'Rice & Curd',name:'Special Curd Rice',priceRupees:199,sourcePage:3),
  MenuCatalogEntry(id:'kg-rice-plain-curd',category:'Rice & Curd',name:'Plain Curd',priceRupees:49,sourcePage:3),
  MenuCatalogEntry(id:'kg-egg-plain-omelette',category:'Egg',name:'Plain Omelette',priceRupees:169,sourcePage:3),
  MenuCatalogEntry(id:'kg-egg-masala-omelette',category:'Egg',name:'Masala Omelette',priceRupees:199,sourcePage:3),
  MenuCatalogEntry(id:'kg-dessert-hot-gulab-jamun-icecream',category:'Desserts',name:'Hot Gulab Jamun With Ice Cream',priceRupees:129,sourcePage:3),
  MenuCatalogEntry(id:'kg-dessert-apricot-delight',category:'Desserts',name:'Apricot Delight',priceRupees:149,sourcePage:3),
  MenuCatalogEntry(id:'kg-dessert-double-ka-meeta',category:'Desserts',name:'Double Ka Meeta',priceRupees:139,sourcePage:3),

  MenuCatalogEntry(id:'kg-veg-biryani',category:'Veg Biryani',name:'Veg Biryani',priceRupees:299,sourcePage:3),
  MenuCatalogEntry(id:'kg-special-veg-biryani',category:'Veg Biryani',name:'Special Veg Biryani',priceRupees:329,sourcePage:3),
  MenuCatalogEntry(id:'kg-mushroom-biryani',category:'Veg Biryani',name:'Mushroom Biryani',priceRupees:329,sourcePage:3),
  MenuCatalogEntry(id:'kg-special-mushroom-biryani',category:'Veg Biryani',name:'Special Mushroom Biryani',priceRupees:349,sourcePage:3),
  MenuCatalogEntry(id:'kg-paneer-biryani',category:'Veg Biryani',name:'Paneer Biryani',priceRupees:329,sourcePage:3),
  MenuCatalogEntry(id:'kg-special-paneer-biryani',category:'Veg Biryani',name:'Special Paneer Biryani',priceRupees:349,sourcePage:3),
  MenuCatalogEntry(id:'kg-veg-mastani-biryani',category:'Veg Biryani',name:'Veg Mastani Biryani',priceRupees:329,sourcePage:3),
  MenuCatalogEntry(id:'kg-avakai-veg-biryani',category:'Veg Biryani',name:'Avakai Veg Biryani',priceRupees:299,sourcePage:3),
  MenuCatalogEntry(id:'kg-ulavacharu-veg-biryani',category:'Veg Biryani',name:'Ulavacharu Veg Biryani',priceRupees:309,sourcePage:3),
];

class MenuCatalogImporter {
  MenuCatalogImporter(this._database);

  final AppDatabase _database;

  Future<int> importReadableItems() async {
    final db = await _database.database;
    var inserted = 0;
    await db.transaction((txn) async {
      final categoryIds = <String, String>{};
      for (final category in kushiGrandCatalog.map((e) => e.category).toSet()) {
        final id = 'kg-category-${category.toLowerCase().replaceAll(RegExp(r'[^a-z0-9]+'), '-')}';
        final now = DateTime.now().toUtc().millisecondsSinceEpoch;
        await txn.insert('categories', {
          'id': id,
          'name': category,
          'sort_order': categoryIds.length,
          'is_active': 1,
          'created_at_utc_ms': now,
          'updated_at_utc_ms': now,
        }, conflictAlgorithm: ConflictAlgorithm.ignore);
        categoryIds[category] = id;
      }

      for (final entry in kushiGrandCatalog) {
        final now = DateTime.now().toUtc().millisecondsSinceEpoch;
        final count = await txn.insert('menu_items', {
          'id': entry.id,
          'category_id': categoryIds[entry.category],
          'name': entry.name,
          'price_paise': entry.priceRupees * 100,
          'tax_rate_basis_points': 0,
          'is_vegetarian': entry.vegetarian ? 1 : 0,
          'is_available': 1,
          'sort_order': 0,
          'source_page': entry.sourcePage,
          'needs_review': 1,
          'created_at_utc_ms': now,
          'updated_at_utc_ms': now,
        }, conflictAlgorithm: ConflictAlgorithm.ignore);
        if (count > 0) inserted++;
      }
    });
    return inserted;
  }
}
