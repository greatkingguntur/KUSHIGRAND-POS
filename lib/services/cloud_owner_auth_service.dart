import 'package:flutter/foundation.dart';
import 'package:supabase_flutter/supabase_flutter.dart' as sb;
import 'package:sqflite/sqflite.dart';

import '../data/app_database.dart';
import '../data/auth_repository.dart';

/// Cloud owner authentication layered over the device-local POS database.
/// Local POS data remains available for offline billing and operations.
class CloudOwnerAuthService {
  CloudOwnerAuthService(this.database);
  final AppDatabase database;

  static const redirectUrl = 'io.supabase.funtastik://login-callback/';

  static Future<void> startGoogleSignIn() async {
    await sb.Supabase.instance.client.auth.signInWithOAuth(
      sb.OAuthProvider.google,
      // Browser OAuth must return to the deployed Flutter origin. Native apps
      // continue using the registered deep-link callback unchanged.
      redirectTo: kIsWeb ? Uri.base.origin : redirectUrl,
    );
  }

  Future<AuthSession> resolveOwnerSession() async {
    final client = sb.Supabase.instance.client;
    final user = client.auth.currentUser;
    if (user == null || user.emailConfirmedAt == null) {
      throw const AuthException('Sign in with a verified Google account to continue.');
    }
    final response = await client.functions.invoke('restaurant-dashboard');
    if (response.status < 200 || response.status >= 300) {
      final body = response.data;
      final reason = body is Map ? body['error']?.toString() : null;
      throw AuthException(reason ?? 'Unable to load your restaurant workspace. Please try again.');
    }
    final body = response.data;
    if (body is! Map) throw const AuthException('The restaurant service returned an invalid response.');
    final memberships = body['restaurants'];
    if (memberships is! List || memberships.isEmpty) {
      throw const AuthException('No active restaurant membership was found for this Google account.');
    }
    final owned = memberships.where((item) => item is Map && item['role'] == 'owner' &&
      item['restaurants'] is Map && item['restaurants']['status'] == 'active').toList();
    if (owned.length != 1) {
      throw const AuthException('Your account must have exactly one active owner restaurant. Contact support if you manage multiple restaurants.');
    }
    final membership = owned.single as Map;
    final restaurantId = membership['restaurant_id']?.toString();
    if (restaurantId == null || restaurantId.isEmpty) {
      throw const AuthException('The owner membership is missing its restaurant reference.');
    }
    final subscriptions = body['subscriptions'];
    final active = subscriptions is List && subscriptions.any((item) => item is Map &&
      item['restaurant_id'] == restaurantId && (item['status'] == 'active' || item['status'] == 'trialing'));
    if (!active) throw const AuthException('Your restaurant subscription is not active. Open the website to review your subscription.');

    final now = DateTime.now().toUtc().millisecondsSinceEpoch;
    final db = await database.database;
    final displayName = (user.userMetadata?['full_name'] ?? user.userMetadata?['name'] ?? user.email ?? 'Restaurant Owner').toString();
    await db.insert('users', {
      'id': user.id, 'display_name': displayName, 'pin_hash': null, 'role': 'owner',
      'is_active': 1, 'created_at_utc_ms': now, 'updated_at_utc_ms': now,
    }, conflictAlgorithm: ConflictAlgorithm.replace);
    return AuthSession(AuthenticatedUser(
      id: user.id, displayName: displayName, role: 'owner',
      permissions: PosPermission.values.toSet(),
    ));
  }
}