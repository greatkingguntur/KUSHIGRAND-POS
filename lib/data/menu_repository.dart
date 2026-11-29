import 'dart:math';

import 'app_database.dart';

class MenuCategory {
  const MenuCategory({
    required this.id,
    required this.name,
    required this.sortOrder,
    required this.isActive,
  });

  final String id;
  final String name;
  final int sortOrder;
  final bool isActive;

  factory MenuCategory.fromMap(Map<String, Object?> map) => MenuCategory(
        id: map['id']! as String,
        name: map['name']! as String,
        sortOrder: map['sort_order']! as int,
        isActive: (map['is_active']! as int) == 1,
      );
}
