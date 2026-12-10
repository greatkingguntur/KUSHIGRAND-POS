import 'package:flutter/foundation.dart';
import 'package:supabase_flutter/supabase_flutter.dart' as sb;
import 'package:sqflite/sqflite.dart';

import '../data/app_database.dart';
import '../data/auth_repository.dart';

/// Supabase is the identity provider for every POS app. Device-local records
/// remain operational/offline data only; they are not used to authenticate.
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
      queryParams: const {'prompt': 'select_account'},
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

  /// Resolves the authenticated Supabase identity against active memberships.
  /// An account with no restaurant yet is still a valid signed-in account.
  Future<AuthSession> resolveSession({String? requiredRole, bool googleOwnerFlow = false}) async {
    final client = sb.Supabase.instance.client;
    final user = client.auth.currentUser;
    if (user == null || user.emailConfirmedAt == null) {
      throw const AuthException('Your account email must be verified before continuing.');
    }

    final response = await client.functions
        .invoke('restaurant-dashboard')
        .timeout(
          const Duration(seconds: 25),
          onTimeout: () => throw const AuthException(
            'Google sign-in succeeded, but loading your workspace timed out. Check your connection and try again.',
          ),
        );
    if (response.status < 200 || response.status >= 300) {
      final body = response.data;
      final reason = body is Map ? body['error']?.toString() : null;
      throw AuthException(reason ?? 'Unable to load your Funtastik workspace. Please try again.');
    }
    final body = response.data;
    if (body is! Map) throw const AuthException('The workspace service returned an invalid response.');
    final rawMemberships = body['restaurants'];
    final memberships = rawMemberships is List
        ? rawMemberships.whereType<Map>().toList()
        : <Map>[];

    Map? selected;
    String role = 'account';
    if (memberships.isNotEmpty) {
      final normalized = memberships.map((m) => Map<String, dynamic>.from(m)).toList();
      if (requiredRole != null) {
        final matches = normalized.where((m) =>
            _normalizeRole(m['role']?.toString()) == requiredRole).toList();
        selected = matches.isEmpty ? null : matches.first;
        if (selected == null) {
          final available = normalized.map((m) => _normalizeRole(m['role']?.toString())).toSet();
          throw AuthException(available.isEmpty
              ? 'No active restaurant staff access was found. Ask the owner to invite this email.'
              : 'This account does not have the $requiredRole role required by this POS app.');
        }
        role = requiredRole;
      } else if (googleOwnerFlow) {
        final matches = normalized.where((m) {
          final candidate = _normalizeRole(m['role']?.toString());
          return candidate == 'owner' || candidate == 'manager';
        }).toList();
        selected = matches.isEmpty ? null : matches.first;
        if (selected != null) {
          role = _normalizeRole(selected['role']?.toString());
        } else {
          // Google authentication itself is valid even before a restaurant is
          // created or an owner membership is attached.
          role = 'account';
        }
      } else {
        selected = _selectMembership(normalized);
        if (selected != null) role = _normalizeRole(selected['role']?.toString());
      }
    } else if (requiredRole != null) {
      throw const AuthException('No active restaurant staff access was found. Ask the owner to invite this email.');
    }

    final displayName = (user.userMetadata?['full_name'] ??
            user.userMetadata?['name'] ??
            user.email ??
            'Funtastik Account')
        .toString();
    final permissions = _permissionsFrom(selected?['permissions'], role);
    // The local SQLite role constraint intentionally remains compatible
    // with legacy offline records. "server" is stored as cashier plus the
    // dedicated server override; an account without a workspace is not added
    // to the operational users table at all.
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

    return AuthSession(AuthenticatedUser(
      id: user.id,
      displayName: displayName,
      role: role,
      permissions: permissions,
    ));
  }

  static Map<String, dynamic>? _selectMembership(List<Map<String, dynamic>> memberships) {
    const priority = ['owner', 'manager', 'cashier', 'server', 'kitchen'];
    for (final role in priority) {
      for (final membership in memberships) {
        if (_normalizeRole(membership['role']?.toString()) == role) return membership;
      }
    }
    return null;
  }

  static String _normalizeRole(String? value) {
    final role = (value ?? '').trim().toLowerCase();
    if (role == 'waiter') return 'server';
    return role;
  }

  static Set<PosPermission> _permissionsFrom(Object? raw, String role) {
    final result = <PosPermission>{};
    if (raw is Map) {
      for (final permission in PosPermission.values) {
        final value = raw[permission.name];
        if (value == true) result.add(permission);
      }
    } else if (raw is List) {
      final names = raw.map((value) => value.toString()).toSet();
      for (final permission in PosPermission.values) {
        if (names.contains(permission.name)) result.add(permission);
      }
    }
    if (role == 'owner') return PosPermission.values.toSet();
    return result;
  }
}
