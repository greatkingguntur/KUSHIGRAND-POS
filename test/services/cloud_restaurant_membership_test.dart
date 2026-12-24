import 'package:flutter_test/flutter_test.dart';
import 'package:kushigrand_pos/services/cloud_restaurant_membership.dart';

void main() {
  CloudRestaurantMembership membership(String id, String role) =>
      CloudRestaurantMembership.fromJson({
        'restaurant_id': id,
        'restaurant_name': 'Restaurant $id',
        'role': role,
        'permissions': <String, bool>{},
      });

  test('reads restaurant name from dashboard nested restaurant object', () {
    final item = CloudRestaurantMembership.fromJson({
      'restaurant_id': 'r1', 'role': 'owner',
      'restaurants': {'name': 'Balaji Namkeen and Sweets'},
    });
    expect(item.restaurantName, 'Balaji Namkeen and Sweets');
  });

  test('normalizes waiter membership to server', () {
    expect(membership('r1', 'waiter').role, 'server');
  });

  test('selects a sole eligible restaurant automatically', () {
    final selected = CloudRestaurantMembershipSelector.select([
      membership('r1', 'owner'),
    ], ownerFlow: true);
    expect(selected?.restaurantId, 'r1');
  });

  test('requires explicit selection when multiple eligible restaurants exist', () {
    expect(
      () => CloudRestaurantMembershipSelector.select([
        membership('r1', 'owner'),
        membership('r2', 'manager'),
      ], ownerFlow: true),
      throwsFormatException,
    );
  });

  test('respects explicit restaurant selection and app role', () {
    final selected = CloudRestaurantMembershipSelector.select([
      membership('r1', 'cashier'),
      membership('r2', 'server'),
    ], selectedRestaurantId: 'r2', requiredRole: 'server');
    expect(selected?.restaurantId, 'r2');
    expect(
      () => CloudRestaurantMembershipSelector.select([
        membership('r1', 'cashier'),
      ], selectedRestaurantId: 'r1', requiredRole: 'server'),
      throwsFormatException,
    );
  });

  test('unified POS membership selection accepts staff roles without app-specific role filters', () {
    final memberships = [
      membership('cashier-restaurant', 'cashier'),
      membership('waiter-restaurant', 'waiter'),
      membership('kitchen-restaurant', 'kitchen'),
    ];

    for (final expected in memberships) {
      final selected = CloudRestaurantMembershipSelector.select(
        memberships,
        selectedRestaurantId: expected.restaurantId,
        ownerFlow: false,
      );
      expect(selected?.restaurantId, expected.restaurantId);
    }
    expect(
      () => CloudRestaurantMembershipSelector.select(
        memberships,
        ownerFlow: false,
      ),
      throwsFormatException,
    );
  });

  test('rejects incomplete membership payloads', () {
    expect(
      () => CloudRestaurantMembership.fromJson({'restaurant_id': 'r1'}),
      throwsFormatException,
    );
  });
}
