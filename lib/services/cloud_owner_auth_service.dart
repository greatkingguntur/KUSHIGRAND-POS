import 'package:flutter/foundation.dart';
import 'package:supabase_flutter/supabase_flutter.dart' as sb;
import 'package:sqflite/sqflite.dart';

import '../data/app_database.dart';
import '../data/auth_repository.dart';
import 'cloud_restaurant_membership.dart';

/// Supabase is the identity provider for the unified Funtastik POS app.
/// Owners, managers and staff sign in through the same flow; the selected
/// restaurant membership supplies the role and permissions. Device-local
/// records remain operational/offline data only and are never credentials.
class CloudOwnerAuthService {
  CloudOwnerAuthService(this.database);
  final AppDatabase database;

  static const redirectUrl = 'io.supabase.funtastik://login-callback/';

  static Future<void> startGoogleSignIn() async {
    final launched = await sb.Supabase.instance.client.auth.signInWithOAuth(
      sb.OAuthProvider.google,
      redirectTo: kIsWeb ? Uri.base.origin : redirectUrl,
      authScreenLaunchMode: kIsWeb
          ? sb.LaunchMode.platformDefault
          : sb.LaunchMode.externalApplication,
    );
    if (!launched) {
      throw const AuthException('Could not open Google sign-in. Please try again.');
    }
  }

  static Future<void> signInWithPassword({
    required String email,
    required String password,
  }) async {
    final result = await sb.Supabase.instance.client.auth.signInWithPassword(
      email: email.trim().toLowerCase(),
      password: password,
    );
    if (result.user == null || result.session == null) {
      throw const AuthException('Sign-in did not return an active account session.');
    }
  }

  /// Loads only active memberships returned by the trusted dashboard endpoint.
  Future<List<CloudRestaurantMembership>> loadMemberships() async {
    final response = await sb.Supabase.instance.client.functions
        .invoke('restaurant-dashboard')
        .timeout(
          const Duration(seconds: 25),
          onTimeout: () => throw const AuthException(
            'Loading your workspace timed out. Check your connection and try again.',
          ),
        );
    if (response.status < 200 || response.status >= 300) {
      final body = response.data;
      final reason = body is Map ? body['error']?.toString() : null;
      throw AuthException(reason ?? 'Unable to load your Funtastik workspace. Please try again.');
    }
    final body = response.data;
    if (body is! Map) {
      throw const AuthException('The workspace service returned an invalid response.');
    }
    final raw = body['restaurants'];
    if (raw == null) return const [];
    if (raw is! List) {
      throw const AuthException('The workspace service returned an invalid membership list.');
    }
    try {
      return raw.whereType<Map>().map((item) =>
          CloudRestaurantMembership.fromJson(Map<String, dynamic>.from(item)))
          .toList(growable: false);
    } on FormatException catch (error) {
      throw AuthException(error.message);
    }
  }

  /// Resolves the authenticated identity against one explicitly selected active
  /// workspace. Multiple eligible memberships always require a user choice.
  Future<AuthSession> resolveSession({
    String? requiredRole,
    bool googleOwnerFlow = false,
    String? selectedRestaurantId,
    String? preferredRestaurantId,
    Future<void> Function(String id)? beforeOpen,
    Future<String?> Function(List<CloudRestaurantMembership>)? onMembershipSelectionRequired,
  }) async {
    final client = sb.Supabase.instance.client;
    final user = client.auth.currentUser;
    if (user == null || user.emailConfirmedAt == null) {
      throw const AuthException('Your account email must be verified before continuing.');
    }

    final memberships = await loadMemberships();
    final eligible = memberships.where((membership) {
      if (requiredRole != null && membership.role != requiredRole) return false;
      if (googleOwnerFlow &&
          membership.role != 'owner' && membership.role != 'manager') {
        return false;
      }
      return true;
    }).toList(growable: false);

    if (requiredRole != null && eligible.isEmpty) {
      throw AuthException(memberships.isEmpty
          ? 'No active restaurant staff access was found. Ask the owner to invite this email.'
          : 'This account does not have the $requiredRole role required by this POS app.');
    }

    String? chosenId = selectedRestaurantId;
    if (chosenId == null && preferredRestaurantId != null &&
        eligible.any((membership) => membership.restaurantId == preferredRestaurantId)) {
      chosenId = preferredRestaurantId;
    }
    if (chosenId == null && eligible.length > 1) {
      final choose = onMembershipSelectionRequired;
      if (choose == null) {
        throw const AuthException(
          'More than one restaurant workspace is available. Select a restaurant before continuing.',
        );
      }
      chosenId = await choose(eligible);
      if (chosenId == null) {
        throw const AuthException('Restaurant selection was cancelled. Choose a workspace to continue.');
      }
    }

    CloudRestaurantMembership? selected;
    try {
      selected = CloudRestaurantMembershipSelector.select(
        memberships,
        selectedRestaurantId: chosenId,
        requiredRole: requiredRole,
        ownerFlow: googleOwnerFlow,
      );
    } on FormatException catch (error) {
      throw AuthException(error.message);
    }

    if (client.auth.currentUser?.id != user.id) {
      throw const AuthException('Account changed. Sign in again.');
    }
    if (selected != null) await beforeOpen?.call(selected.restaurantId);
    final role = selected?.role ?? 'account';
    final displayName = (user.userMetadata?['full_name'] ??
            user.userMetadata?['name'] ??
            user.email ??
            'Funtastik Account')
        .toString();
    final permissions = permissionsFrom(selected?.permissions, role);

    // The local SQLite role constraint intentionally remains compatible
    // with legacy offline records. "server" is stored as cashier plus the
    // dedicated server override; account-only users are not operational users.
    if (role != 'account') {
      final now = DateTime.now().toUtc().millisecondsSinceEpoch;
      final db = await database.database;
      await db.insert('users', {
        'id': user.id,
        'display_name': displayName,
        'pin_hash': null,
        'role': role == 'server' ? 'cashier' : role,
        'is_active': 1,
        'created_at_utc_ms': now,
        'updated_at_utc_ms': now,
      }, conflictAlgorithm: ConflictAlgorithm.replace);
      if (role == 'server') {
        await db.insert('staff_role_overrides', {
          'user_id': user.id,
          'role': 'server',
          'updated_at_utc_ms': now,
        }, conflictAlgorithm: ConflictAlgorithm.replace);
      }
    }

    return AuthSession(
      AuthenticatedUser(
        id: user.id,
        displayName: displayName,
        role: role,
        permissions: permissions,
      ),
      restaurantId: selected?.restaurantId,
      restaurantName: selected?.restaurantName,
    );
  }

  static Set<PosPermission> permissionsFrom(Object? raw, String role) {
    final result = <PosPermission>{};
    if (raw is Map) {
      for (final permission in PosPermission.values) {
        if (raw[permission.name] == true) result.add(permission);
      }
    } else if (raw is List) {
      final names = raw.map((value) => value.toString()).toSet();
      for (final permission in PosPermission.values) {
        if (names.contains(permission.name)) result.add(permission);
      }
    }
    if (role == 'owner') return PosPermission.values.toSet();
    if (raw == null || (raw is Map && !PosPermission.values.any((p) => raw.containsKey(p.name)))) {
      return AuthRepository.defaultsFor(role);
    }
    return result;
  }
}
