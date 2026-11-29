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
  MenuCatalogEntry(id:'kg-bread-tandoori-roti-plain',category:'Indian Breads',name:'Tandoori Roti - Plain',priceRupees:49,sourcePage:8,vegetarian:true),
  MenuCatalogEntry(id:'kg-bread-tandoori-roti-butter',category:'Indian Breads',name:'Tandoori Roti - Butter',priceRupees:59,sourcePage:8,vegetarian:true),
  MenuCatalogEntry(id:'kg-bread-naan-plain',category:'Indian Breads',name:'Naan - Plain',priceRupees:69,sourcePage:8,vegetarian:true),
  MenuCatalogEntry(id:'kg-bread-naan-butter',category:'Indian Breads',name:'Naan - Butter',priceRupees:79,sourcePage:8,vegetarian:true),
  MenuCatalogEntry(id:'kg-bread-kulcha-plain',category:'Indian Breads',name:'Kulcha - Plain',priceRupees:69,sourcePage:8,vegetarian:true),
  MenuCatalogEntry(id:'kg-bread-kulcha-masala',category:'Indian Breads',name:'Kulcha - Masala',priceRupees:89,sourcePage:8,vegetarian:true),
  MenuCatalogEntry(id:'kg-bread-methi-paratha',category:'Indian Breads',name:'Methi Paratha',priceRupees:69,sourcePage:8,vegetarian:true),
  MenuCatalogEntry(id:'kg-bread-kashmiri-naan',category:'Indian Breads',name:'Kashmiri Naan',priceRupees:149,sourcePage:8,vegetarian:true),
  MenuCatalogEntry(id:'kg-bread-mutton-keema-naan',category:'Indian Breads',name:'Mutton Keema Naan',priceRupees:199,sourcePage:8,vegetarian:false),
  MenuCatalogEntry(id:'kg-bread-bread-basket',category:'Indian Breads',name:'Indian Bread Basket',priceRupees:249,sourcePage:8,vegetarian:true),
  MenuCatalogEntry(id:'kg-kebab-paneer-tikka',category:'Tandoori Kebabs',name:'Paneer Tikka',priceRupees:309,sourcePage:8,vegetarian:true),
  MenuCatalogEntry(id:'kg-kebab-malai-paneer-tikka',category:'Tandoori Kebabs',name:'Malai Paneer Tikka',priceRupees:319,sourcePage:8,vegetarian:true),
  MenuCatalogEntry(id:'kg-kebab-hariyali-paneer-tikka',category:'Tandoori Kebabs',name:'Hariyali Paneer Tikka',priceRupees:319,sourcePage:8,vegetarian:true),
  MenuCatalogEntry(id:'kg-kebab-tandoori-chicken-half',category:'Tandoori Kebabs',name:'Tandoori Chicken - Half',priceRupees:359,sourcePage:8,vegetarian:false),
  MenuCatalogEntry(id:'kg-kebab-tandoori-chicken-full',category:'Tandoori Kebabs',name:'Tandoori Chicken - Full',priceRupees:599,sourcePage:8,vegetarian:false),
  MenuCatalogEntry(id:'kg-kebab-tangdi-half',category:'Tandoori Kebabs',name:'Tangdi Kabab - Half',priceRupees:259,sourcePage:8,vegetarian:false),
  MenuCatalogEntry(id:'kg-kebab-tangdi-full',category:'Tandoori Kebabs',name:'Tangdi Kabab - Full',priceRupees:399,sourcePage:8,vegetarian:false),
  MenuCatalogEntry(id:'kg-kebab-chicken-kalmi-half',category:'Tandoori Kebabs',name:'Chicken Kalmi Kebab - Half',priceRupees:239,sourcePage:8,vegetarian:false),
  MenuCatalogEntry(id:'kg-kebab-chicken-kalmi-full',category:'Tandoori Kebabs',name:'Chicken Kalmi Kebab - Full',priceRupees:379,sourcePage:8,vegetarian:false),
  MenuCatalogEntry(id:'kg-kebab-murgh-afghani',category:'Tandoori Kebabs',name:'Murgh Afghani Kebab',priceRupees:349,sourcePage:8,vegetarian:false),
  MenuCatalogEntry(id:'kg-kebab-chicken-tikka',category:'Tandoori Kebabs',name:'Chicken Tikka',priceRupees:339,sourcePage:8,vegetarian:false),
  MenuCatalogEntry(id:'kg-kebab-hariyali-chicken-tikka',category:'Tandoori Kebabs',name:'Hariyali Chicken Tikka',priceRupees:349,sourcePage:8,vegetarian:false),
  MenuCatalogEntry(id:'kg-kebab-fish-tikka',category:'Tandoori Kebabs',name:'Fish Tikka',priceRupees:349,sourcePage:8,vegetarian:false),
  MenuCatalogEntry(id:'kg-kebab-vanjaram-small',category:'Tandoori Kebabs',name:'Tandoori Vanjaram - Small',priceRupees:349,sourcePage:8,vegetarian:false),
  MenuCatalogEntry(id:'kg-kebab-vanjaram-big',category:'Tandoori Kebabs',name:'Tandoori Vanjaram - Big',priceRupees:799,sourcePage:8,vegetarian:false),
  MenuCatalogEntry(id:'kg-biryani-hyderabadi-chicken-dum',category:'Non Veg Biryani',name:'Hyderabadi Chicken Dum Biryani',priceRupees:329,sourcePage:8,vegetarian:false),
  MenuCatalogEntry(id:'kg-biryani-chicken-frypiece',category:'Non Veg Biryani',name:'Chicken Frypiece Biryani',priceRupees:329,sourcePage:8,vegetarian:false),
  MenuCatalogEntry(id:'kg-biryani-chicken-moghalai',category:'Non Veg Biryani',name:'Chicken Moghalai Biryani',priceRupees:349,sourcePage:8,vegetarian:false),
  MenuCatalogEntry(id:'kg-biryani-tangdi',category:'Non Veg Biryani',name:'Tangdi Biryani',priceRupees:339,sourcePage:8,vegetarian:false),
  MenuCatalogEntry(id:'kg-biryani-joint',category:'Non Veg Biryani',name:'Joint Biryani',priceRupees:349,sourcePage:8,vegetarian:false),
  MenuCatalogEntry(id:'kg-biryani-chicken-tikka',category:'Non Veg Biryani',name:'Chicken Tikka Biryani',priceRupees:349,sourcePage:8,vegetarian:false),
  MenuCatalogEntry(id:'kg-biryani-chicken-afgani',category:'Non Veg Biryani',name:'Chicken Afgani Biryani',priceRupees:349,sourcePage:8,vegetarian:false),
  MenuCatalogEntry(id:'kg-biryani-tandoori-chicken',category:'Non Veg Biryani',name:'Tandoori Chicken Biryani',priceRupees:349,sourcePage:8,vegetarian:false),
  MenuCatalogEntry(id:'kg-biryani-dilkush',category:'Non Veg Biryani',name:'Dilkush Biryani',priceRupees:359,sourcePage:8,vegetarian:false),
  MenuCatalogEntry(id:'kg-biryani-chicken-lollipop',category:'Non Veg Biryani',name:'Lolipop Biryani',priceRupees:359,sourcePage:8,vegetarian:false),
  MenuCatalogEntry(id:'kg-biryani-chicken-65',category:'Non Veg Biryani',name:'Chicken 65 Biryani',priceRupees:359,sourcePage:8,vegetarian:false),
  MenuCatalogEntry(id:'kg-biryani-special-chicken',category:'Non Veg Biryani',name:'Special Chicken Biryani',priceRupees:359,sourcePage:8,vegetarian:false),
  MenuCatalogEntry(id:'kg-biryani-ulavacharu-chicken',category:'Non Veg Biryani',name:'Ulavacharu Chicken Biryani',priceRupees:349,sourcePage:8,vegetarian:false),
  MenuCatalogEntry(id:'kg-biryani-gongura-chicken',category:'Non Veg Biryani',name:'Gongura Chicken Biryani',priceRupees:339,sourcePage:8,vegetarian:false),
  MenuCatalogEntry(id:'kg-biryani-mutton-frypiece',category:'Non Veg Biryani',name:'Mutton Frypiece Biryani',priceRupees:439,sourcePage:8,vegetarian:false),
  MenuCatalogEntry(id:'kg-biryani-mutton-keema',category:'Non Veg Biryani',name:'Mutton Keema Biryani',priceRupees:459,sourcePage:8,vegetarian:false),
  MenuCatalogEntry(id:'kg-biryani-mutton-keema-ulavacharu',category:'Non Veg Biryani',name:'Mutton Keema Ulavacharu Biryani',priceRupees:449,sourcePage:8,vegetarian:false),
  MenuCatalogEntry(id:'kg-biryani-prawn-fry',category:'Non Veg Biryani',name:'Prawn Fry Biryani',priceRupees:389,sourcePage:8,vegetarian:false),
  MenuCatalogEntry(id:'kg-biryani-mixed-nonveg',category:'Non Veg Biryani',name:'Mixed Non Veg Biryani',priceRupees:449,sourcePage:8,vegetarian:false),
  MenuCatalogEntry(id:'kg-biryani-kushi-grand-special',category:'Non Veg Biryani',name:'Kushi Grand Special Biryani',priceRupees:469,sourcePage:8,vegetarian:false),
  MenuCatalogEntry(id:'kg-chinese-chicken-majestic',category:'Chinese Starters',name:'Chicken Majestic',priceRupees:329,sourcePage:9,vegetarian:false),
  MenuCatalogEntry(id:'kg-chinese-chicken-555',category:'Chinese Starters',name:'Chicken 555',priceRupees:329,sourcePage:9,vegetarian:false),
  MenuCatalogEntry(id:'kg-chinese-dragon-chicken',category:'Chinese Starters',name:'Dragon Chicken',priceRupees:329,sourcePage:9,vegetarian:false),
  MenuCatalogEntry(id:'kg-chinese-hongkong-chicken',category:'Chinese Starters',name:'Hongkong Chicken',priceRupees:339,sourcePage:9,vegetarian:false),
  MenuCatalogEntry(id:'kg-chinese-singapore-chicken',category:'Chinese Starters',name:'Singapore Chicken',priceRupees:339,sourcePage:9,vegetarian:false),
  MenuCatalogEntry(id:'kg-chinese-lemon-chicken',category:'Chinese Starters',name:'Lemon Chicken',priceRupees:339,sourcePage:9,vegetarian:false),
  MenuCatalogEntry(id:'kg-chinese-hunan-chicken',category:'Chinese Starters',name:'Hunan Chicken',priceRupees:329,sourcePage:9,vegetarian:false),
  MenuCatalogEntry(id:'kg-chinese-malaysian-cream-chicken-stick',category:'Chinese Starters',name:'Malaysian Cream Chicken Stick',priceRupees:389,sourcePage:9,vegetarian:false),
  MenuCatalogEntry(id:'kg-chinese-chicken-lollipop',category:'Chinese Starters',name:'Chicken Lolipop',priceRupees:329,sourcePage:9,vegetarian:false),
  MenuCatalogEntry(id:'kg-chinese-cashew-chicken-dry-roast',category:'Chinese Starters',name:'Cashewnut Chicken Dry Roast',priceRupees:349,sourcePage:9,vegetarian:false),
  MenuCatalogEntry(id:'kg-chinese-garlic-chicken',category:'Chinese Starters',name:'Garlic Chicken',priceRupees:329,sourcePage:9,vegetarian:false),
  MenuCatalogEntry(id:'kg-chinese-garlic-prawn',category:'Chinese Starters',name:'Garlic Prawn',priceRupees:379,sourcePage:9,vegetarian:false),
  MenuCatalogEntry(id:'kg-chinese-garlic-fish',category:'Chinese Starters',name:'Garlic Fish',priceRupees:369,sourcePage:9,vegetarian:false),
  MenuCatalogEntry(id:'kg-chinese-chilli-wine-fish',category:'Chinese Starters',name:'Chilli Wine Fish',priceRupees:379,sourcePage:9,vegetarian:false),
  MenuCatalogEntry(id:'kg-chinese-mongolian-fish',category:'Chinese Starters',name:'Mongolian Fish',priceRupees:379,sourcePage:9,vegetarian:false),
  MenuCatalogEntry(id:'kg-chinese-apollo-fish',category:'Chinese Starters',name:'Apollo Fish',priceRupees:379,sourcePage:9,vegetarian:false),
  MenuCatalogEntry(id:'kg-chinese-panko-fried-fish-prawn',category:'Chinese Starters',name:'Panko Fried Fish & Prawn',priceRupees:399,sourcePage:9,vegetarian:false),
  MenuCatalogEntry(id:'kg-chinese-butter-garlic-prawn',category:'Chinese Starters',name:'Butter Garlic Prawn',priceRupees:379,sourcePage:9,vegetarian:false),
  MenuCatalogEntry(id:'kg-chinese-loose-prawn',category:'Chinese Starters',name:'Loose Prawn',priceRupees:379,sourcePage:9,vegetarian:false),
  MenuCatalogEntry(id:'kg-chinese-golden-fried-prawn',category:'Chinese Starters',name:'Golden Fried Prawn',priceRupees:369,sourcePage:9,vegetarian:false),
  MenuCatalogEntry(id:'kg-chinese-chilli-oyster-lamb',category:'Chinese Starters',name:'Chilli Oyster Lamb',priceRupees:439,sourcePage:9,vegetarian:false),
  MenuCatalogEntry(id:'kg-chinese-chilli-egg',category:'Chinese Starters',name:'Chilli Egg',priceRupees:259,sourcePage:9,vegetarian:false),
  MenuCatalogEntry(id:'kg-chinese-egg-65',category:'Chinese Starters',name:'Egg 65',priceRupees:259,sourcePage:9,vegetarian:false),
  MenuCatalogEntry(id:'kg-noodles-veg-soft',category:'Chinese Noodles',name:'Veg Soft Noodles',priceRupees:279,sourcePage:9,vegetarian:true),
  MenuCatalogEntry(id:'kg-noodles-veg-schezwan',category:'Chinese Noodles',name:'Veg Schezwan Noodles',priceRupees:279,sourcePage:9,vegetarian:true),
  MenuCatalogEntry(id:'kg-noodles-veg-hakka',category:'Chinese Noodles',name:'Veg Hakka Noodles',priceRupees:279,sourcePage:9,vegetarian:true),
  MenuCatalogEntry(id:'kg-noodles-veg-singapore',category:'Chinese Noodles',name:'Veg Singapore Noodles',priceRupees:279,sourcePage:9,vegetarian:true),
  MenuCatalogEntry(id:'kg-noodles-egg-soft',category:'Chinese Noodles',name:'Soft Noodles - Egg',priceRupees:289,sourcePage:9,vegetarian:false),
  MenuCatalogEntry(id:'kg-noodles-chicken-soft',category:'Chinese Noodles',name:'Soft Noodles - Chicken',priceRupees:309,sourcePage:9,vegetarian:false),
  MenuCatalogEntry(id:'kg-noodles-prawn-soft',category:'Chinese Noodles',name:'Soft Noodles - Prawn',priceRupees:369,sourcePage:9,vegetarian:false),
  MenuCatalogEntry(id:'kg-noodles-mix-soft',category:'Chinese Noodles',name:'Soft Noodles - Mix',priceRupees:379,sourcePage:9,vegetarian:false),
  MenuCatalogEntry(id:'kg-noodles-egg-schezwan',category:'Chinese Noodles',name:'Schezwan Noodles - Egg',priceRupees:289,sourcePage:9,vegetarian:false),
  MenuCatalogEntry(id:'kg-noodles-chicken-schezwan',category:'Chinese Noodles',name:'Schezwan Noodles - Chicken',priceRupees:309,sourcePage:9,vegetarian:false),
  MenuCatalogEntry(id:'kg-noodles-mix-schezwan',category:'Chinese Noodles',name:'Schezwan Noodles - Mix',priceRupees:379,sourcePage:9,vegetarian:false),
  MenuCatalogEntry(id:'kg-rice-veg-fried',category:'Chinese Rice',name:'Veg Fried Rice',priceRupees:279,sourcePage:9,vegetarian:true),
  MenuCatalogEntry(id:'kg-rice-veg-schezwan-fried',category:'Chinese Rice',name:'Veg Schezwan Fried Rice',priceRupees:279,sourcePage:9,vegetarian:true),
  MenuCatalogEntry(id:'kg-rice-paneer-fried',category:'Chinese Rice',name:'Paneer Fried Rice',priceRupees:309,sourcePage:9,vegetarian:true),
  MenuCatalogEntry(id:'kg-rice-special-paneer-fried',category:'Chinese Rice',name:'Special Paneer Fried Rice',priceRupees:349,sourcePage:9,vegetarian:true),
  MenuCatalogEntry(id:'kg-rice-jeera',category:'Chinese Rice',name:'Jeera Rice',priceRupees:259,sourcePage:9,vegetarian:true),
  MenuCatalogEntry(id:'kg-rice-mushroom-fried',category:'Chinese Rice',name:'Mushroom Fried Rice',priceRupees:299,sourcePage:9,vegetarian:true),
  MenuCatalogEntry(id:'kg-rice-special-mushroom-fried',category:'Chinese Rice',name:'Special Mushroom Fried Rice',priceRupees:349,sourcePage:9,vegetarian:true),
  MenuCatalogEntry(id:'kg-rice-mixed-veg-fried',category:'Chinese Rice',name:'Mixed Veg Fried Rice',priceRupees:309,sourcePage:9,vegetarian:true),
  MenuCatalogEntry(id:'kg-rice-special-veg-fried',category:'Chinese Rice',name:'Special Veg Fried Rice',priceRupees:339,sourcePage:9,vegetarian:true),
  MenuCatalogEntry(id:'kg-rice-egg-fried',category:'Chinese Rice',name:'Egg Fried Rice',priceRupees:299,sourcePage:9,vegetarian:false),
  MenuCatalogEntry(id:'kg-rice-chicken-fried',category:'Chinese Rice',name:'Chicken Fried Rice',priceRupees:319,sourcePage:9,vegetarian:false),
  MenuCatalogEntry(id:'kg-rice-mixed-fried',category:'Chinese Rice',name:'Mixed Fried Rice',priceRupees:369,sourcePage:9,vegetarian:false),
  MenuCatalogEntry(id:'kg-rice-prawn-fried',category:'Chinese Rice',name:'Prawn Fried Rice',priceRupees:369,sourcePage:9,vegetarian:false),
  MenuCatalogEntry(id:'kg-rice-schezwan-egg',category:'Chinese Rice',name:'Schezwan Egg Fried Rice',priceRupees:299,sourcePage:9,vegetarian:false),
  MenuCatalogEntry(id:'kg-rice-schezwan-chicken',category:'Chinese Rice',name:'Schezwan Chicken Fried Rice',priceRupees:319,sourcePage:9,vegetarian:false),
  MenuCatalogEntry(id:'kg-rice-schezwan-mixed',category:'Chinese Rice',name:'Schezwan Mixed Fried Rice',priceRupees:369,sourcePage:9,vegetarian:false),
  MenuCatalogEntry(id:'kg-rice-hunan-egg',category:'Chinese Rice',name:'Hunan Egg Fried Rice',priceRupees:299,sourcePage:9,vegetarian:false),
  MenuCatalogEntry(id:'kg-rice-hunan-chicken',category:'Chinese Rice',name:'Hunan Chicken Fried Rice',priceRupees:319,sourcePage:9,vegetarian:false),
  MenuCatalogEntry(id:'kg-rice-hunan-mixed',category:'Chinese Rice',name:'Hunan Mixed Fried Rice',priceRupees:369,sourcePage:9,vegetarian:false),
  MenuCatalogEntry(id:'kg-rice-thai-egg',category:'Chinese Rice',name:'Thai Egg Fried Rice',priceRupees:299,sourcePage:9,vegetarian:false),
  MenuCatalogEntry(id:'kg-rice-thai-chicken',category:'Chinese Rice',name:'Thai Chicken Fried Rice',priceRupees:319,sourcePage:9,vegetarian:false),
  MenuCatalogEntry(id:'kg-rice-thai-mixed',category:'Chinese Rice',name:'Thai Mixed Fried Rice',priceRupees:369,sourcePage:9,vegetarian:false),
  MenuCatalogEntry(id:'kg-rice-special-chicken-fried',category:'Chinese Rice',name:'Special Chicken Fried Rice',priceRupees:379,sourcePage:9,vegetarian:false),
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
