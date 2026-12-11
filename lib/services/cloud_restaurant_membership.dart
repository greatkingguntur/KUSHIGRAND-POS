/// A restaurant workspace the signed-in identity is authorized to access.
class CloudRestaurantMembership {
  const CloudRestaurantMembership({
    required this.restaurantId,
    required this.restaurantName,
    required this.role,
    required this.permissions,
  });

  final String restaurantId;
  final String restaurantName;
  final String role;
  final Object? permissions;

  factory CloudRestaurantMembership.fromJson(Map<String, dynamic> json) {
    final id = json['restaurant_id'] ?? json['id'];
    final restaurant = json['restaurants'];
    final nestedName = restaurant is Map ? restaurant['name'] : null;
    final name = json['restaurant_name'] ?? nestedName ?? json['name'];
    final role = json['role'];
    if (id is! String || id.trim().isEmpty ||
        name is! String || name.trim().isEmpty ||
        role is! String || role.trim().isEmpty) {
      throw const FormatException('Restaurant membership is incomplete.');
    }
    return CloudRestaurantMembership(
      restaurantId: id.trim(),
      restaurantName: name.trim(),
      role: _normalizeRole(role),
      permissions: json['permissions'],
    );
  }

  static String _normalizeRole(String value) {
    final role = value.trim().toLowerCase();
    return role == 'waiter' ? 'server' : role;
  }
}

/// Resolves workspace selection without silently choosing the first tenant.
class CloudRestaurantMembershipSelector {
  static CloudRestaurantMembership? select(
    List<CloudRestaurantMembership> memberships, {
    String? selectedRestaurantId,
    String? requiredRole,
    bool ownerFlow = false,
  }) {
    final eligible = memberships.where((membership) {
      if (requiredRole != null && membership.role != requiredRole) return false;
      if (ownerFlow && membership.role != 'owner' && membership.role != 'manager') {
        return false;
      }
      return true;
    }).toList(growable: false);

    if (selectedRestaurantId != null) {
      for (final membership in eligible) {
        if (membership.restaurantId == selectedRestaurantId) return membership;
      }
      throw const FormatException(
        'The selected restaurant is not an active workspace for this account or app role.',
      );
    }
    if (eligible.length > 1) {
      throw const FormatException(
        'More than one restaurant workspace is available. Select a restaurant before continuing.',
      );
    }
    return eligible.isEmpty ? null : eligible.single;
  }
}
