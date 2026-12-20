import 'dart:async';

import 'package:flutter/foundation.dart' show kIsWeb, setEquals;
import 'package:supabase_flutter/supabase_flutter.dart' as sb;
import 'package:flutter_svg/flutter_svg.dart';

// Flutter 3.50 deprecates the umbrella import; keep it until the stable
// Material UI package migration is complete for this app.
// ignore: deprecated_member_use
import 'package:flutter/material.dart';

import 'platform/platform_startup_policy.dart';
import 'data/app_database.dart';
import 'platform/database_factory_initializer.dart';
import 'data/auth_repository.dart';
import 'data/dashboard_repository.dart';
import 'data/sync_queue_repository.dart';
import 'pages/billing_page.dart';
import 'pages/kiosk_page.dart';
import 'pages/business_management_page.dart';
import 'pages/hotel_management_page.dart';
import 'pages/menu_page.dart';
import 'pages/kitchen_page.dart';
import 'pages/dining_tables_page.dart';
import 'pages/orders_page.dart' show OrdersPage;
import 'pages/sales_reports_page.dart';
import 'pages/payroll_page.dart';
import 'pages/inventory_page.dart';
import 'pages/backup_management_page.dart';
import 'pages/staff_management_page.dart';
import 'pages/settings_hub_page.dart';
import 'pages/cloud_terminal_pairing_page.dart';
import 'services/cloud_sync_runtime.dart';
import 'services/workspace_storage.dart';
import 'services/master_sync_runtime.dart';
import 'services/database_maintenance_lock.dart';
import 'services/terminal_sync_runtime.dart';
import 'services/terminal_background_sync.dart';
import 'services/production_telemetry.dart';
import 'services/cloud_owner_auth_service.dart';
import 'services/cloud_restaurant_membership.dart';
import 'services/cloud_pos_device_enrollment_service.dart';
import 'services/cloud_owner_onboarding_service.dart';
import 'services/cloud_terminal_secure_store.dart';

const String posAppMode = String.fromEnvironment('POS_APP', defaultValue: 'main');

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  // Select the browser SQLite implementation before any repository opens DB.
  await initializePlatformDatabaseFactory();
  await sb.Supabase.initialize(
    url: const String.fromEnvironment('SUPABASE_URL', defaultValue: 'https://fviuwzfjaajlcpmucoct.supabase.co'),
    publishableKey: const String.fromEnvironment('SUPABASE_ANON_KEY', defaultValue: 'sb_publishable_UeD1aXFZeJn18vaiQ54oUA_UqNwsMB5'),
    authOptions: const sb.FlutterAuthClientOptions(authFlowType: sb.AuthFlowType.pkce),
  );
  ProductionTelemetry.instance.install();
  await WorkspaceStorage.restore();
  await AppDatabase.instance.database;
  // WorkManager is an Android background execution service. The Web app
  // keeps foreground cloud sync, but must not initialize the native worker.
  if (PlatformStartupPolicy.shouldInitializeBackgroundSync(isWeb: kIsWeb)) {
    await TerminalBackgroundSyncScheduler.instance.initialize();
  }
  CloudSyncRuntime.instance.start();
  runApp(const KushiGrandPosApp());
}

class KushiGrandPosApp extends StatelessWidget {
  const KushiGrandPosApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Funtastik POS™',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        useMaterial3: true,
        colorScheme: ColorScheme.fromSeed(
          seedColor: const Color(0xFF9B82D6),
          brightness: Brightness.light,
        ),
        scaffoldBackgroundColor: const Color(0xFFFAF8FF),
        appBarTheme: const AppBarTheme(
          backgroundColor: Color(0xFFF1ECFB),
          foregroundColor: Color(0xFF34264F),
          surfaceTintColor: Colors.transparent,
          elevation: 0,
        ),
        navigationBarTheme: NavigationBarThemeData(
          backgroundColor: const Color(0xFFF1ECFB),
          indicatorColor: const Color(0xFFDCCFF5),
          labelTextStyle: WidgetStateProperty.resolveWith(
            (states) => TextStyle(
              color: states.contains(WidgetState.selected)
                  ? const Color(0xFF513B7A)
                  : const Color(0xFF665D73),
              fontWeight: states.contains(WidgetState.selected)
                  ? FontWeight.w700
                  : FontWeight.w500,
            ),
          ),
        ),
        cardTheme: CardThemeData(
          color: const Color(0xFFFFFEFF),
          surfaceTintColor: Colors.transparent,
          elevation: 1,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(18),
            side: const BorderSide(color: Color(0xFFE8E0F5)),
          ),
        ),
      ),
      home: const AuthGate(),
    );
  }
}

class AuthGate extends StatefulWidget {
  const AuthGate({super.key});
  @override
  State<AuthGate> createState() => _AuthGateState();
}

class _AuthGateState extends State<AuthGate> with WidgetsBindingObserver {
  final email = TextEditingController();
  final password = TextEditingController();
  // Keep pairing inputs owned by AuthGate while the dialog route is mounted.
  bool loading = true;
  bool submitting = false;
  bool setup = false;
  bool showPassword = false;
  bool adminLogin = false;
  bool standaloneBilling = false;
  bool obscurePassword = true;
  String? error;
  AuthSession? session;
  StreamSubscription<sb.AuthState>? _cloudAuthSubscription;
  bool _completingCloudSignIn = false;
  bool _googleOAuthPending = false;
  Timer? _googleOAuthWatchdog;
  Timer? _accessTimer;
  sb.RealtimeChannel? _signals;
  final _offlineAge = Stopwatch();
  bool _checkingAccess = false;

  void _stopAccess() {
    _accessTimer?.cancel();
    final signals = _signals;
    _signals = null;
    if (signals != null) sb.Supabase.instance.client.removeChannel(signals);
  }

  void _lock(String message) {
    if (!mounted || session == null) return;
    _stopAccess();
    Navigator.of(context).popUntil((route) => route.isFirst);
    setState(() {
      session = null;
      loading = false;
      submitting = false;
      password.clear();
      error = message;
    });
  }

  void _watchAccess(AuthSession active) {
    _stopAccess();
    password.clear();
    if (active.restaurantId == null) return;
    _offlineAge..reset()..start();
    _accessTimer = Timer.periodic(const Duration(seconds: 30), (_) => _verifyAccess());
    _signals = sb.Supabase.instance.client.channel('access-${active.user.id}')
      .onPostgresChanges(event: sb.PostgresChangeEvent.insert, schema: 'public',
        table: 'pos_access_signals',
        filter: sb.PostgresChangeFilter(type: sb.PostgresChangeFilterType.eq,
          column: 'user_id', value: active.user.id),
        callback: (_) => _verifyAccess())
      .subscribe();
  }

  Future<void> _verifyAccess() async {
    final active = session;
    if (active == null || active.restaurantId == null) return;
    if (_offlineAge.elapsed >= const Duration(minutes: 15)) {
      _lock('Offline access expired. Reconnect and sign in.');
      return;
    }
    if (_checkingAccess) return;
    _checkingAccess = true;
    try {
      final client = sb.Supabase.instance.client;
      final rows = await CloudOwnerAuthService(AppDatabase.instance).loadMemberships();
      if (!mounted || session != active) return;
      if (client.auth.currentUser?.id != active.user.id ||
          !rows.any((m) => m.restaurantId == active.restaurantId &&
              m.role == active.user.role && setEquals(
                CloudOwnerAuthService.permissionsFrom(m.permissions, m.role), active.user.permissions))) {
        _lock('Your restaurant access changed. Sign in again.');
        return;
      }
      _offlineAge.reset();
    } on sb.FunctionException catch (e) {
      if (session == active && (e.status == 401 || e.status == 403)) {
        _lock('Session ended. Sign in again.');
      }
    } catch (_) {
      // A transport outage cannot extend the last successful authorization.
    } finally {
      _checkingAccess = false;
    }
  }

  Future<void> _openWorkspace(String id) async {
    final user = sb.Supabase.instance.client.auth.currentUser!;
    final runtime = CloudSyncRuntime.instance;
    runtime.stop();
    try {
      await TerminalSyncRuntime.instance.stopAndWait();
      await MasterSyncRuntime.instance.stop();
      while (runtime.isBusy) {
        await Future<void>.delayed(const Duration(milliseconds: 100));
      }
      if (kIsWeb) {
        await WorkspaceStorage.open(id, user.id);
      } else {
        final lock = await DatabaseMaintenanceLock.forApplicationDatabase();
        await lock.synchronized(() => WorkspaceStorage.open(id, user.id));
      }
    } finally {
      runtime.start();
    }
  }

  Future<void> _switchWorkspace() async {
    if (_completingCloudSignIn || session == null) return;
    final previous = session;
    try {
      final rows = await CloudOwnerAuthService(AppDatabase.instance).loadMemberships();
      if (!mounted || previous != session) return;
      final eligible = rows.where((m) => _requiredStaffRole == null
          ? ['owner', 'manager'].contains(m.role) : m.role == _requiredStaffRole).toList();
      final id = await _chooseRestaurantMembership(eligible);
      if (id == null || !mounted || session != previous || id == previous?.restaurantId) return;
      _stopAccess();
      setState(() { session = null; loading = true; });
      await WidgetsBinding.instance.endOfFrame;
      await _completeCloudSignIn(googleOwnerFlow: _requiredStaffRole == null, selectedId: id);
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Unable to switch restaurants. Please retry online.')));
      }
    }
  }



  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _cloudAuthSubscription = sb.Supabase.instance.client.auth.onAuthStateChange.listen(
      (event) {
        // Supabase Flutter exchanges the PKCE callback before publishing the
        // resulting session. Accept any session-bearing event while the
        // Google flow is pending, not only signedIn, to avoid a stuck button
        // if the SDK restores/emits the session through another event.
        final authSession = event.session;
        if (event.event == sb.AuthChangeEvent.signedOut) {
          _lock('Session ended. Sign in again.');
          return;
        }
        if (session != null && authSession?.user.id != session?.user.id) {
          _lock('Account changed. Sign in again.');
        }
        if (authSession != null && session == null) {
          final provider = authSession.user.appMetadata['provider']?.toString();
          if (_googleOAuthPending || provider == 'google') {
            _googleOAuthWatchdog?.cancel();
            _completeCloudSignIn(googleOwnerFlow: true);
          }
        }
      },
      onError: (Object streamError, StackTrace stackTrace) {
        if (!mounted) return;
        setState(() {
          submitting = false;
          error = 'Google authentication callback failed: $streamError';
        });
        _googleOAuthPending = false;
        _googleOAuthWatchdog?.cancel();
      },
    );
    _load();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // Some Android browsers return to the app after the OAuth callback has
    // completed without a timely stream notification. Re-check the persisted
    // Supabase session when the app becomes active.
    if (state == AppLifecycleState.resumed && session != null) {
      _verifyAccess();
      return;
    }
    if (state == AppLifecycleState.resumed && session == null) {
      // Allow the SDK's deep-link handler a moment to exchange the PKCE code,
      // then inspect the persisted session as a fallback.
      Future<void>.delayed(const Duration(seconds: 2), () {
        if (!mounted || session != null) return;
        final current = sb.Supabase.instance.client.auth.currentSession;
        if (current != null) {
          final provider = current.user.appMetadata['provider']?.toString();
          _googleOAuthWatchdog?.cancel();
          _completeCloudSignIn(
            googleOwnerFlow: _googleOAuthPending || provider == 'google',
          );
        }
      });
    }
  }

  Future<void> _ensureMasterCloudEnrollment(AuthSession actor) async {
    if (kIsWeb || posAppMode != 'main' ||
        (!actor.isOwner && actor.user.role != 'manager')) {
      return;
    }

    const cloudUrl = String.fromEnvironment(
      'SUPABASE_URL',
      defaultValue: 'https://fviuwzfjaajlcpmucoct.supabase.co',
    );
    const cloudKey = String.fromEnvironment(
      'SUPABASE_PUBLISHABLE_KEY',
      defaultValue: 'sb_publishable_UeD1aXFZeJn18vaiQ54oUA_UqNwsMB5',
    );
    if (cloudUrl.isEmpty || cloudKey.isEmpty) {
      return;
    }

    final store = CloudTerminalSecureStore();
    // Do not register a second Master terminal on every login. A stored
    // credential is the stable installation identity; owners can re-enroll
    // explicitly if the server has revoked it.
    final existingDeviceCredential = await store.readDeviceCredential();
    if (existingDeviceCredential != null &&
        existingDeviceCredential.restaurantId == actor.restaurantId) {
      return;
    }
    // This installation has one active terminal credential slot. When the
    // owner switches to another selected workspace, clear the previous
    // tenant's credential before enrolling against the newly selected tenant.
    if (existingDeviceCredential != null) {
      await store.clearDeviceCredential();
    }

    final authSession = sb.Supabase.instance.client.auth.currentSession;
    final user = sb.Supabase.instance.client.auth.currentUser;
    final emailAddress = user?.email;
    final refreshToken = authSession?.refreshToken;
    if (authSession == null || user == null || emailAddress == null ||
        refreshToken == null || refreshToken.isEmpty) {
      return;
    }

    final ownerSession = CloudOwnerSession(
      accessToken: authSession.accessToken,
      refreshToken: refreshToken,
      userId: user.id,
      email: emailAddress,
      expiresAt: null,
    );
    final api = CloudPosDeviceEnrollmentService(
      supabaseUrl: Uri.parse(cloudUrl),
      publishableKey: cloudKey,
    );
    try {
      final restaurantId = actor.restaurantId;
      if (restaurantId == null || restaurantId.isEmpty) return;
      final deviceId = await api.registerDevice(
        session: ownerSession,
        restaurantId: restaurantId,
        displayName: 'Master POS - Android',
        appRole: 'master',
        platform: 'android',
      );
      final activated = await api.activateDevice(
        session: ownerSession,
        restaurantId: restaurantId,
        deviceId: deviceId,
      );
      if (!activated) {
        throw StateError('Master terminal activation was not approved.');
      }
      final credential = await api.issueCredential(
        session: ownerSession,
        restaurantId: restaurantId,
        deviceId: deviceId,
      );
      await store.saveDeviceCredential(
        restaurantId: restaurantId,
        deviceId: deviceId,
        token: credential.token,
        tokenVersion: credential.tokenVersion,
      );
      await CloudSyncRuntime.instance.syncNow();
    } catch (error) {
      // Cloud enrollment must never prevent an otherwise valid POS login.
      debugPrint('Master cloud enrollment was not completed: $error');
    } finally {
      api.close();
    }
  }

  Future<String?> _chooseRestaurantMembership(
    List<CloudRestaurantMembership> memberships,
  ) async {
    final last = await WorkspaceStorage.last(sb.Supabase.instance.client.auth.currentUser!.id);
    if (!mounted) return null;
    return showDialog<String>(
      context: context,
      barrierDismissible: false,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Choose your restaurant'),
        content: SizedBox(
          width: 420,
          child: ListView.separated(
            shrinkWrap: true,
            itemCount: memberships.length,
            separatorBuilder: (_, __) => const Divider(height: 1),
            itemBuilder: (context, index) {
              final membership = memberships[index];
              return ListTile(
                leading: const CircleAvatar(child: Icon(Icons.storefront_outlined)),
                title: Text(membership.restaurantName),
                subtitle: Text(membership.restaurantId == last ? '${membership.role} · Last used' : membership.role),
                trailing: const Icon(Icons.chevron_right),
                onTap: () => Navigator.of(dialogContext).pop(membership.restaurantId),
              );
            },
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(),
            child: const Text('Cancel'),
          ),
        ],
      ),
    );
  }

  Future<void> _completeCloudSignIn({required bool googleOwnerFlow, String? selectedId}) async {
    if (!mounted || _completingCloudSignIn || session != null) return;
    _completingCloudSignIn = true;
    setState(() { submitting = true; error = null; });
    try {
      final cloud = await CloudOwnerAuthService(AppDatabase.instance).resolveSession(googleOwnerFlow: _requiredStaffRole == null, selectedRestaurantId: selectedId, beforeOpen: _openWorkspace, requiredRole: _requiredStaffRole, onMembershipSelectionRequired: _chooseRestaurantMembership);
      if (googleOwnerFlow) await _ensureMasterCloudEnrollment(cloud);
      if (sb.Supabase.instance.client.auth.currentUser?.id != cloud.user.id) {
        throw const AuthException('Session changed while signing in.');
      }
      if (mounted) {
        setState(() {
          session = cloud;
          _watchAccess(cloud);
          adminLogin = false;
          setup = false;
          loading = false;
          submitting = false;
        });
      }
    } catch (e) {
      if (mounted) { setState(() { error = e.toString(); loading = false; submitting = false; }); }
    } finally {
      _completingCloudSignIn = false;
      _googleOAuthPending = false;
      _googleOAuthWatchdog?.cancel();
    }
  }

  Future<void> _signInWithGoogle() async {
    if (submitting) return;
    setState(() { submitting = true; error = null; });
    _googleOAuthPending = true;
    _googleOAuthWatchdog?.cancel();
    _googleOAuthWatchdog = Timer(const Duration(seconds: 45), () {
      if (!mounted || !_googleOAuthPending || session != null) return;
      final current = sb.Supabase.instance.client.auth.currentSession;
      if (current != null) {
        _completeCloudSignIn(googleOwnerFlow: true);
        return;
      }
      setState(() {
        submitting = false;
        error = 'Google returned to Funtastik, but Supabase did not deliver a session. Please try again; callback diagnostics are needed.';
      });
      _googleOAuthPending = false;
    });
    try {
      await CloudOwnerAuthService.startGoogleSignIn();
      // The browser opens separately. Supabase Flutter receives the callback
      // and publishes the session through onAuthStateChange.
    } catch (e) {
      _googleOAuthPending = false;
      _googleOAuthWatchdog?.cancel();
      if (mounted) setState(() { submitting = false; error = e.toString(); });
    }
  }

  String? get _requiredStaffRole => switch (posAppMode) {
    'billing' => 'cashier',
    'server' => 'server',
    'kitchen' => 'kitchen',
    _ => null,
  };

  Future<void> _load() async {
    final client = sb.Supabase.instance.client;
    final current = client.auth.currentUser;
    if (current != null) {
      final provider = current.appMetadata['provider']?.toString();
      _completeCloudSignIn(googleOwnerFlow: provider == 'google');
      return;
    }
    if (mounted) {
      setState(() {
        loading = false;
        adminLogin = true;
        standaloneBilling = false;
        setup = false;
      });
    }
  }

  Future<void> _signInWithEmail() async {
    if (email.text.trim().isEmpty || password.text.isEmpty) {
      setState(() => error = 'Enter your work email and password.');
      return;
    }
    if (submitting) return;
    setState(() { submitting = true; error = null; });
    try {
      await CloudOwnerAuthService.signInWithPassword(
        email: email.text,
        password: password.text,
      );
      final cloud = await CloudOwnerAuthService(AppDatabase.instance).resolveSession(
        googleOwnerFlow: _requiredStaffRole == null, beforeOpen: _openWorkspace,
        requiredRole: _requiredStaffRole,
        onMembershipSelectionRequired: _chooseRestaurantMembership,
      );
      if (posAppMode == 'main' && !cloud.isOwner &&
          cloud.user.role != 'manager' && cloud.user.role != 'account') {
        throw const AuthException('Use the Billing, Waiter or Kitchen POS app assigned to your staff role.');
      }
      if (mounted) { setState(() {
        session = cloud;
        _watchAccess(cloud);
        adminLogin = false;
        loading = false;
        submitting = false;
      }); }
    } catch (e) {
      await sb.Supabase.instance.client.auth.signOut(scope: sb.SignOutScope.local);
      if (mounted) setState(() { error = e.toString(); loading = false; submitting = false; });
    }
  }

  Future<void> _pairUsingCloudCode() async {
    await Navigator.of(context).push(MaterialPageRoute<void>(
      builder: (_) => const CloudTerminalPairingPage(appRole: posAppMode),
    ));
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _stopAccess();
    _cloudAuthSubscription?.cancel();
    _googleOAuthWatchdog?.cancel();
    email.dispose();
    password.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (session != null) {
      return PosShell(
        key: ValueKey(session!.restaurantId),
        onSwitch: _switchWorkspace,
        session: session!,
        standaloneBilling: standaloneBilling,
        onSignOut: () async {
          _lock('Signing out…');
          try {
            await CloudTerminalSecureStore().clearOwnerCredentials();
            await sb.Supabase.instance.client.auth.signOut(scope: sb.SignOutScope.global);
          } catch (_) {
            if (mounted) {
              setState(() => error = 'Global sign-out could not be confirmed. Reconnect and retry.');
            }
            return;
          }
          if (mounted) {
            setState(() {
              session = null;
              error = null;
              showPassword = false;
              password.clear();
            });
          }
        },
      );
    }
    if (loading) return const Scaffold(body: Center(child: CircularProgressIndicator()));

    final width = MediaQuery.sizeOf(context).width;
    final compact = width < 420;
    final theme = Theme.of(context);

    return Scaffold(
      body: Container(
        decoration: const BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [Colors.white, Color(0xFFFDFEFF), Color(0xFFE7F0FF)],
            stops: [0, 0.55, 1],
          ),
        ),
        child: SafeArea(
          child: Center(
            child: SingleChildScrollView(
              padding: EdgeInsets.all(compact ? 20 : 28),
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 440),
                child: Card(
                  color: Colors.white,
                  elevation: 5,
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
                  child: Padding(
                    padding: EdgeInsets.all(compact ? 24 : 36),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Center(
                          child: SvgPicture.asset(
                            'assets/funtastik_brand_logo.svg',
                            width: compact ? 250 : 290,
                            height: compact ? 100 : 112,
                            fit: BoxFit.contain,
                            semanticsLabel: 'Funtastik',
                          ),
                        ),
                        const SizedBox(height: 12),
                        const Text('Sign in to your Funtastik workspace.',
                          textAlign: TextAlign.center,
                          style: TextStyle(fontSize: 15, color: Color(0xFF555555))),
                        if (error != null) ...[
                          const SizedBox(height: 16),
                          Text(error!, textAlign: TextAlign.center,
                            style: TextStyle(color: theme.colorScheme.error)),
                        ],
                        const SizedBox(height: 22),
                        SizedBox(height: 52, child: OutlinedButton.icon(
                          onPressed: submitting ? null : _signInWithGoogle,
                          icon: const Icon(Icons.g_mobiledata, size: 32, color: Color(0xFF4285F4)),
                          label: Text(submitting ? 'Connecting…' : 'Continue with Google',
                            style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600)),
                          style: OutlinedButton.styleFrom(
                            foregroundColor: Colors.black87,
                            side: const BorderSide(color: Color(0xFFDADADA)),
                            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                          ),
                        )),
                        const Padding(
                          padding: EdgeInsets.symmetric(vertical: 18),
                          child: Row(children: [
                            Expanded(child: Divider()),
                            Padding(padding: EdgeInsets.symmetric(horizontal: 12), child: Text('OR')),
                            Expanded(child: Divider()),
                          ]),
                        ),
                        const Text('Staff sign in', style: TextStyle(fontWeight: FontWeight.w700)),
                        const SizedBox(height: 12),
                        TextField(controller: email, keyboardType: TextInputType.emailAddress,
                          autofillHints: const [AutofillHints.username, AutofillHints.email],
                          textInputAction: TextInputAction.next,
                          decoration: const InputDecoration(labelText: 'Work email',
                            prefixIcon: Icon(Icons.email_outlined), border: OutlineInputBorder())),
                        const SizedBox(height: 14),
                        TextField(controller: password, obscureText: obscurePassword,
                          autofillHints: const [AutofillHints.password],
                          textInputAction: TextInputAction.done,
                          onSubmitted: (_) { if (!submitting) _signInWithEmail(); },
                          decoration: InputDecoration(labelText: 'Password',
                            prefixIcon: const Icon(Icons.lock_outline), border: const OutlineInputBorder(),
                            suffixIcon: IconButton(
                              tooltip: obscurePassword ? 'Show password' : 'Hide password',
                              onPressed: () => setState(() => obscurePassword = !obscurePassword),
                              icon: Icon(obscurePassword ? Icons.visibility_outlined : Icons.visibility_off_outlined)))),
                        const SizedBox(height: 20),
                        SizedBox(height: 52, child: FilledButton.icon(
                          onPressed: submitting ? null : _signInWithEmail,
                          icon: submitting
                              ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))
                              : const Icon(Icons.login),
                          label: Text(submitting ? 'Please wait…' : 'Sign in as Staff'))),
                        if (posAppMode != 'main')
                          Align(alignment: Alignment.center, child: TextButton(
                            onPressed: submitting ? null : _pairUsingCloudCode,
                            child: const Text('Register this device'))),
                        const SizedBox(height: 10),
                        const Text('Use the same account you use on Funtastik Web POS.',
                          textAlign: TextAlign.center,
                          style: TextStyle(fontSize: 12, color: Color(0xFF777777))),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );

  }
}

class AccountWorkspacePage extends StatelessWidget {
  const AccountWorkspacePage({
    super.key,
    required this.displayName,
    required this.onSignOut,
  });

  final String displayName;
  final VoidCallback onSignOut;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('Funtastik Account'),
        actions: [
          IconButton(
            tooltip: 'Sign out',
            onPressed: onSignOut,
            icon: const Icon(Icons.logout),
          ),
        ],
      ),
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 560),
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Card(
              child: Padding(
                padding: const EdgeInsets.all(28),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Icon(Icons.verified_user_outlined, size: 58),
                    const SizedBox(height: 18),
                    Text('Welcome, $displayName',
                      textAlign: TextAlign.center,
                      style: Theme.of(context).textTheme.headlineSmall?.copyWith(
                        fontWeight: FontWeight.w800,
                      )),
                    const SizedBox(height: 12),
                    const Text(
                      'Your Google account is connected. There is no active restaurant workspace linked to this account yet. You can continue using your Funtastik account; ask your restaurant owner to invite this email or finish workspace setup on Funtastik Web POS.',
                      textAlign: TextAlign.center,
                    ),
                    const SizedBox(height: 22),
                    OutlinedButton.icon(
                      onPressed: onSignOut,
                      icon: const Icon(Icons.logout),
                      label: const Text('Sign out'),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class PosShell extends StatefulWidget {
  const PosShell({super.key, this.onSwitch, required this.session, required this.onSignOut, this.standaloneBilling = false});
  final AuthSession session;
  final VoidCallback onSignOut;
  final VoidCallback? onSwitch;
  final bool standaloneBilling;

  @override
  State<PosShell> createState() => _PosShellState();
}

class _PosShellState extends State<PosShell> {
  int selectedIndex = 0;
  int _billingRefreshToken = 0;
  // Retained for Billing terminal tab lifecycle in restricted shells.
  int _billingPageRevision = 0;
  late final List<Widget?> _pageCache;

  @override
  void initState() {
    super.initState();
    _pageCache = List<Widget?>.filled(destinations.length, null);
    _pageCache[0] = DashboardPage(actor: widget.session, onOpenPage: _selectPage);
    TerminalSyncRuntime.instance.start();
    // WorkManager persists the schedule beyond this widget/app process.
    unawaited(TerminalBackgroundSyncScheduler.instance.ensureScheduledIfPaired());
  }

  Widget _pageAt(int index) {
    return _pageCache[index] ??= switch (index) {
      0 => DashboardPage(actor: widget.session, onOpenPage: _selectPage),
      1 => BillingPage(actor: widget.session, refreshToken: _billingRefreshToken),
      2 => MenuPage(actor: widget.session),
      3 => OrdersPage(actor: widget.session),
      4 => KitchenPage(actor: widget.session),
      5 => DiningTablesPage(actor: widget.session),
      6 => SalesReportsPage(actor: widget.session),
      7 => InventoryPage(actor: widget.session),
      8 => SettingsHubPage(actor: widget.session, appRole: posAppMode),
      9 => BackupManagementPage(actor: widget.session),
      10 => PayrollPage(actor: widget.session),
      11 => KioskPage(actor: widget.session),
      12 => BusinessManagementPage(actor: widget.session),
      13 => const HotelManagementPage(),
      _ => FeaturePlaceholder(title: destinations[index].label),
    };
  }

  void _selectPage(int index) {
    if (index < 0 || index >= destinations.length) return;
    setState(() {
      selectedIndex = index;
      if (index == 1) {
        // Update the existing BillingPage State so its unsent cart survives,
        // while didUpdateWidget reloads the current menu catalogue.
        _billingRefreshToken++;
        _pageCache[1] = BillingPage(
          actor: widget.session,
          refreshToken: _billingRefreshToken,
        );
      }
      _pageAt(index);
    });
  }

  @override
  void dispose() {
    TerminalSyncRuntime.instance.stop();
    super.dispose();
  }

  static const destinations = <NavigationDestination>[
    NavigationDestination(icon: Icon(Icons.space_dashboard_outlined), selectedIcon: Icon(Icons.space_dashboard), label: 'Dashboard'),
    NavigationDestination(icon: Icon(Icons.point_of_sale_outlined), selectedIcon: Icon(Icons.point_of_sale), label: 'Billing'),
    NavigationDestination(icon: Icon(Icons.restaurant_menu_outlined), selectedIcon: Icon(Icons.restaurant_menu), label: 'Menu'),
    NavigationDestination(icon: Icon(Icons.receipt_long_outlined), selectedIcon: Icon(Icons.receipt_long), label: 'Orders'),
    NavigationDestination(icon: Icon(Icons.soup_kitchen_outlined), selectedIcon: Icon(Icons.soup_kitchen), label: 'Kitchen'),
    NavigationDestination(icon: Icon(Icons.table_restaurant_outlined), selectedIcon: Icon(Icons.table_restaurant), label: 'Tables'),
    NavigationDestination(icon: Icon(Icons.analytics_outlined), selectedIcon: Icon(Icons.analytics), label: 'Reports'),
    NavigationDestination(icon: Icon(Icons.inventory_2_outlined), selectedIcon: Icon(Icons.inventory_2), label: 'Inventory'),
    NavigationDestination(icon: Icon(Icons.settings_outlined), selectedIcon: Icon(Icons.settings), label: 'Settings'),
    NavigationDestination(icon: Icon(Icons.backup_outlined), selectedIcon: Icon(Icons.backup), label: 'Backups'),
    NavigationDestination(icon: Icon(Icons.account_balance_wallet_outlined), selectedIcon: Icon(Icons.account_balance_wallet), label: 'Payroll'),
    NavigationDestination(icon: Icon(Icons.storefront_outlined), selectedIcon: Icon(Icons.storefront), label: 'Kiosk'),
    NavigationDestination(icon: Icon(Icons.business_center_outlined), selectedIcon: Icon(Icons.business_center), label: 'Business'),
    NavigationDestination(icon: Icon(Icons.hotel_outlined), selectedIcon: Icon(Icons.hotel), label: 'Hotel'),
  ];

  @override
  Widget build(BuildContext context) {
    if (widget.session.user.role == 'account') {
      return AccountWorkspacePage(
        displayName: widget.session.user.displayName,
        onSignOut: widget.onSignOut,
      );
    }
    if (posAppMode == 'server') return _buildServerShell(context);
    if (posAppMode == 'billing') {
      final standaloneOwner = widget.standaloneBilling && widget.session.isOwner;
      return _buildRestrictedTerminalShell(
        context,
        title: 'Funtastik POS™ · Billing',
        pages: [
          BillingPage(
            key: ValueKey('terminal-billing-$_billingPageRevision'),
            actor: widget.session,
          ),
          OrdersPage(actor: widget.session),
          // Standalone Billing owners manage their own menu without Master POS.
          if (standaloneOwner) MenuPage(actor: widget.session),
          if (standaloneOwner) StaffManagementPage(actor: widget.session),
        ],
        destinations: [
          const NavigationDestination(icon: Icon(Icons.point_of_sale_outlined), selectedIcon: Icon(Icons.point_of_sale), label: 'Billing'),
          const NavigationDestination(icon: Icon(Icons.receipt_long_outlined), selectedIcon: Icon(Icons.receipt_long), label: 'Orders'),
          if (standaloneOwner) const NavigationDestination(icon: Icon(Icons.restaurant_menu_outlined), selectedIcon: Icon(Icons.restaurant_menu), label: 'Menu'),
          if (standaloneOwner) const NavigationDestination(icon: Icon(Icons.people_alt_outlined), selectedIcon: Icon(Icons.people_alt), label: 'Staff'),
        ],
      );
    }
    if (posAppMode == 'kiosk') return KioskPage(actor: widget.session, dedicatedMode: true);
    if (posAppMode == 'hotel') return const HotelManagementPage();
    if (posAppMode == 'kitchen') {
      return _buildRestrictedTerminalShell(
        context,
        title: 'Funtastik POS™ · Kitchen',
        pages: [KitchenPage(actor: widget.session)],
        destinations: const [
          NavigationDestination(icon: Icon(Icons.soup_kitchen_outlined), selectedIcon: Icon(Icons.soup_kitchen), label: 'Kitchen'),
        ],
      );
    }
    final wide = MediaQuery.sizeOf(context).width >= 840;
    return Scaffold(
      drawer: wide ? null : Drawer(
        width: (MediaQuery.sizeOf(context).width * .82).clamp(280.0, 360.0).toDouble(),
        child: SafeArea(
          child: Column(children: [
            Container(
              width: double.infinity,
              padding: const EdgeInsets.fromLTRB(20, 22, 16, 18),
              color: Theme.of(context).colorScheme.surfaceContainerHighest.withValues(alpha: .45),
              child: Row(children: [
                CircleAvatar(
                  radius: 23,
                  backgroundColor: Theme.of(context).colorScheme.primaryContainer,
                  child: Icon(Icons.restaurant, color: Theme.of(context).colorScheme.primary),
                ),
                const SizedBox(width: 12),
                Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text('Funtastik POS™', style: Theme.of(context).textTheme.titleLarge?.copyWith(fontWeight: FontWeight.w800)),
                  Text(widget.session.user.displayName, style: Theme.of(context).textTheme.bodySmall),
                ])),
                IconButton(tooltip: 'Close menu', onPressed: () => Navigator.pop(context), icon: const Icon(Icons.close)),
              ]),
            ),
            Expanded(child: ListView(padding: const EdgeInsets.symmetric(vertical: 8), children: [
              _drawerItem(context, 0),
              const Divider(height: 18),
              Padding(padding: const EdgeInsets.fromLTRB(18, 4, 18, 6),
                child: Text('DAILY OPERATIONS', style: Theme.of(context).textTheme.labelLarge?.copyWith(color: Theme.of(context).colorScheme.primary, fontWeight: FontWeight.bold))),
              _drawerItem(context, 1),
              _drawerItem(context, 3),
              _drawerItem(context, 4),
              _drawerItem(context, 5),
              const Divider(height: 18),
              _drawerItem(context, 2),
              _drawerItem(context, 7),
              _drawerItem(context, 6),
              const Divider(height: 18),
              Padding(padding: const EdgeInsets.fromLTRB(18, 4, 18, 6),
                child: Text('MANAGEMENT', style: Theme.of(context).textTheme.labelLarge?.copyWith(color: Theme.of(context).colorScheme.primary, fontWeight: FontWeight.bold))),
              _drawerItem(context, 8),
              _drawerItem(context, 9),
              _drawerItem(context, 10),
              _drawerItem(context, 11),
              _drawerItem(context, 12),
              _drawerItem(context, 13),
            ])),
            const Divider(height: 1),
            ListTile(
              leading: const Icon(Icons.logout),
              title: const Text('Sign out'),
              onTap: () { Navigator.pop(context); widget.onSignOut(); },
            ),
          ]),
        ),
      ),
      appBar: AppBar(
        leading: wide ? null : Builder(builder: (context) => IconButton(
          tooltip: 'Open navigation menu',
          icon: const Icon(Icons.menu),
          onPressed: () => Scaffold.of(context).openDrawer(),
        )),
        title: Row(children: [
          // Keep the restaurant mark visible alongside the Funtastik brand.
          const Icon(Icons.restaurant, size: 25),
          const SizedBox(width: 8),
          SvgPicture.asset(
            'assets/funtastik_brand_logo.svg',
            width: 104,
            height: 42,
            fit: BoxFit.contain,
            semanticsLabel: 'Funtastik',
          ),
        ]),
        actions: [
          if (MediaQuery.sizeOf(context).width >= 600)
            Padding(padding: const EdgeInsets.symmetric(horizontal: 8), child: Center(child: Text(widget.session.user.displayName))),
          IconButton(tooltip: 'Switch restaurant', onPressed: widget.onSwitch, icon: const Icon(Icons.swap_horiz)),
          IconButton(tooltip: 'Sign out all devices', onPressed: widget.onSignOut, icon: const Icon(Icons.logout)),
          AnimatedBuilder(
            animation: TerminalSyncRuntime.instance,
            builder: (context, _) {
              final sync = TerminalSyncRuntime.instance;
              final stats = sync.queueStats;
              final pending = stats['pending']! + stats['in_progress']!;
              final failed = stats['failed']!;
              final label = !sync.isPaired
                  ? 'Local mode'
                  : !sync.masterReachable
                      ? 'Offline • $pending pending'
                      : sync.isBusy
                          ? 'Syncing'
                          : failed > 0
                              ? 'Sync attention'
                              : pending > 0
                                  ? '$pending pending'
                                  : 'Synced';
              final icon = !sync.isPaired || !sync.masterReachable
                  ? Icons.cloud_off
                  : sync.isBusy || pending > 0
                      ? Icons.sync
                      : failed > 0
                          ? Icons.cloud_sync
                          : Icons.cloud_done;
              final compact = MediaQuery.sizeOf(context).width < 600;
              return Row(mainAxisSize: MainAxisSize.min, children: [
                if (!compact)
                  IconButton(
                    tooltip: sync.isBusy ? 'Synchronization in progress' : 'Sync now',
                    onPressed: sync.isPaired && !sync.isBusy ? sync.syncNow : null,
                    icon: const Icon(Icons.sync),
                  ),
                if (failed > 0)
                  IconButton(
                    tooltip: 'View failed sync events',
                    onPressed: () => _showSyncFailures(context),
                    icon: const Icon(Icons.error_outline, color: Colors.deepOrange),
                  ),
                Tooltip(
                  message: '$label${sync.lastError == null ? '' : '\n${sync.lastError}'}',
                  child: compact
                      ? IconButton(
                          tooltip: label,
                          onPressed: sync.isPaired && !sync.isBusy ? sync.syncNow : null,
                          icon: Icon(icon, color: const Color(0xFF176B55)),
                        )
                      : Chip(
                          avatar: Icon(icon, size: 16, color: const Color(0xFF176B55)),
                          label: Text(label, maxLines: 1, overflow: TextOverflow.ellipsis),
                          visualDensity: VisualDensity.compact,
                          side: BorderSide.none,
                          backgroundColor: const Color(0xFFEAF4EF),
                        ),
                ),
              ]);
            },
          ),
          SizedBox(width: MediaQuery.sizeOf(context).width < 360 ? 4 : 12),
        ],
      ),
      body: Row(children: [
        if (wide) NavigationRail(
          selectedIndex: selectedIndex,
          onDestinationSelected: _selectPage,
          labelType: NavigationRailLabelType.all,
          destinations: destinations.map((item) => NavigationRailDestination(
            icon: item.icon, selectedIcon: item.selectedIcon, label: Text(item.label),
          )).toList(),
        ),
        if (wide) const VerticalDivider(width: 1),
        Expanded(child: IndexedStack(
          index: selectedIndex,
          children: _pageCache.map((page) => page ?? const SizedBox.shrink()).toList(growable: false),
        )),
      ]),
      bottomNavigationBar: wide ? null : NavigationBar(
        // Keep the phone navigation to five destinations. The previous ten-item
        // NavigationBar exceeded the available width on phones and clipped labels.
        selectedIndex: selectedIndex < 4 ? selectedIndex : 4,
        onDestinationSelected: (value) {
          if (value == 4) {
            _showMoreNavigation(context);
          } else {
            _selectPage(value);
          }
        },
        destinations: const [
          NavigationDestination(icon: Icon(Icons.space_dashboard_outlined), selectedIcon: Icon(Icons.space_dashboard), label: 'Home'),
          NavigationDestination(icon: Icon(Icons.point_of_sale_outlined), selectedIcon: Icon(Icons.point_of_sale), label: 'Billing'),
          NavigationDestination(icon: Icon(Icons.restaurant_menu_outlined), selectedIcon: Icon(Icons.restaurant_menu), label: 'Menu'),
          NavigationDestination(icon: Icon(Icons.receipt_long_outlined), selectedIcon: Icon(Icons.receipt_long), label: 'Orders'),
          NavigationDestination(icon: Icon(Icons.more_horiz), selectedIcon: Icon(Icons.more_horiz), label: 'More'),
        ],
      ),
    );
  }
  
  Widget _buildServerShell(BuildContext context) {
    final pages = <Widget>[
      DiningTablesPage(actor: widget.session),
      OrdersPage(actor: widget.session),
    ];
    return Scaffold(
      appBar: AppBar(
        title: const Row(children: [
          Icon(Icons.room_service_outlined),
          SizedBox(width: 10),
          Text('Funtastik POS™ · Waiter', style: TextStyle(fontWeight: FontWeight.w800)),
        ]),
        actions: [
          AnimatedBuilder(
            animation: TerminalSyncRuntime.instance,
            builder: (context, _) {
              final sync = TerminalSyncRuntime.instance;
              final pending = sync.queueStats['pending']! + sync.queueStats['in_progress']!;
              return Tooltip(
                message: !sync.isPaired
                    ? 'Local mode'
                    : !sync.masterReachable
                        ? 'Offline • $pending pending'
                        : pending > 0
                            ? '$pending changes waiting to sync'
                            : 'Synced',
                child: IconButton(
                  onPressed: sync.isPaired && !sync.isBusy ? sync.syncNow : null,
                  icon: Icon(
                    !sync.isPaired || !sync.masterReachable
                        ? Icons.cloud_off
                        : pending > 0
                            ? Icons.sync
                            : Icons.cloud_done,
                    color: Theme.of(context).colorScheme.primary,
                  ),
                ),
              );
            },
          ),
          IconButton(tooltip: 'Switch restaurant', onPressed: widget.onSwitch, icon: const Icon(Icons.swap_horiz)),
          IconButton(
            tooltip: 'Sign out all devices',
            onPressed: widget.onSignOut,
            icon: const Icon(Icons.logout),
          ),
        ],
      ),
      body: IndexedStack(index: selectedIndex.clamp(0, 1).toInt(), children: pages),
      bottomNavigationBar: NavigationBar(
        selectedIndex: selectedIndex.clamp(0, 1).toInt(),
        onDestinationSelected: (index) => setState(() => selectedIndex = index),
        destinations: const [
          NavigationDestination(
            icon: Icon(Icons.table_restaurant_outlined),
            selectedIcon: Icon(Icons.table_restaurant),
            label: 'Tables & Orders',
          ),
          NavigationDestination(
            icon: Icon(Icons.receipt_long_outlined),
            selectedIcon: Icon(Icons.receipt_long),
            label: 'Order Status',
          ),
        ],
      ),
    );
  }

  Widget _buildRestrictedTerminalShell(
    BuildContext context, {
    required String title,
    required List<Widget> pages,
    required List<NavigationDestination> destinations,
  }) {
    final compact = MediaQuery.sizeOf(context).width < 600;
    final pageIndex = selectedIndex.clamp(0, pages.length - 1).toInt();
    return Scaffold(
      appBar: AppBar(
        title: Text(title, style: const TextStyle(fontWeight: FontWeight.w800)),
        actions: [
          AnimatedBuilder(
            animation: TerminalSyncRuntime.instance,
            builder: (context, _) {
              final sync = TerminalSyncRuntime.instance;
              final pending = sync.queueStats['pending']! + sync.queueStats['in_progress']!;
              final unavailable = !sync.isPaired || !sync.masterReachable;
              final label = unavailable
                  ? 'Offline • $pending pending'
                  : pending > 0
                      ? '$pending pending'
                      : 'Synced';
              return Tooltip(
                message: label,
                child: IconButton(
                  onPressed: sync.isPaired && !sync.isBusy ? sync.syncNow : null,
                  icon: Icon(
                    unavailable ? Icons.cloud_off : pending > 0 ? Icons.sync : Icons.cloud_done,
                    color: Theme.of(context).colorScheme.primary,
                  ),
                ),
              );
            },
          ),
          IconButton(tooltip: 'Switch restaurant', onPressed: widget.onSwitch, icon: const Icon(Icons.swap_horiz)),
          IconButton(
            tooltip: 'Sign out all devices',
            onPressed: widget.onSignOut,
            icon: const Icon(Icons.logout),
          ),
          SizedBox(width: compact ? 4 : 12),
        ],
      ),
      body: IndexedStack(index: pageIndex, children: pages),
      bottomNavigationBar: destinations.length < 2
          ? null
          : NavigationBar(
              selectedIndex: pageIndex,
              onDestinationSelected: (index) => setState(() {
                if (index == 0) _billingPageRevision++;
                selectedIndex = index;
              }),
              destinations: destinations,
            ),
    );
  }

  Widget _drawerItem(BuildContext context, int index) {
    final destination = destinations[index];
    final selected = selectedIndex == index;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
      child: ListTile(
        leading: destination.icon,
        title: Text(destination.label, style: TextStyle(
          fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
          color: selected ? Theme.of(context).colorScheme.primary : null,
        )),
        selected: selected,
        selectedTileColor: Theme.of(context).colorScheme.primaryContainer.withValues(alpha: .65),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
        onTap: () {
          Navigator.pop(context);
          _selectPage(index);
        },
      ),
    );
  }

  Future<void> _showMoreNavigation(BuildContext context) async {
    final selected = await showModalBottomSheet<int>(
      context: context,
      showDragHandle: true,
      builder: (sheetContext) => SafeArea(
        child: ListView(
          shrinkWrap: true,
          children: [
            for (var index = 4; index < destinations.length; index++)
              ListTile(
                leading: destinations[index].selectedIcon,
                title: Text(destinations[index].label),
                selected: selectedIndex == index,
                onTap: () => Navigator.pop(sheetContext, index),
              ),
          ],
        ),
      ),
    );
    if (selected != null && mounted) {
      _selectPage(selected);
    }
  }
}

Future<void> _showSyncFailures(BuildContext context) async {
  final failures = await SyncQueueRepository(AppDatabase.instance).getFailedEvents();
  if (!context.mounted) return;
  await showDialog<void>(
    context: context,
    builder: (dialogContext) => AlertDialog(
      title: const Text('Failed sync events'),
      content: SizedBox(
        width: 520,
        child: failures.isEmpty
            ? const Text('No failed events remain.')
            : ListView.separated(
                shrinkWrap: true,
                itemCount: failures.length,
                separatorBuilder: (_, __) => const Divider(height: 20),
                itemBuilder: (context, index) {
                  final event = failures[index];
                  final created = event['created_at_utc_ms'] as int?;
                  final date = created == null
                      ? 'Unknown time'
                      : DateTime.fromMillisecondsSinceEpoch(created).toLocal().toString();
                  return Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        '${event['entity_type']} • ${event['operation']}',
                        style: Theme.of(context).textTheme.titleSmall,
                      ),
                      Text('ID: ${event['entity_id']}'),
                      Text('Attempts: ${event['attempt_count']} • Created: $date'),
                      const SizedBox(height: 4),
                      Text(
                        (event['last_error'] as String?) ?? 'No error detail recorded.',
                        style: TextStyle(color: Theme.of(context).colorScheme.error),
                      ),
                    ],
                  );
                },
              ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(dialogContext).pop(),
          child: const Text('Close'),
        ),
      ],
    ),
  );
}

class DashboardPage extends StatefulWidget {
  const DashboardPage({super.key, required this.actor, this.onOpenPage});
  final AuthSession actor;
  final ValueChanged<int>? onOpenPage;
  @override
  State<DashboardPage> createState() => _DashboardPageState();
}

class _DashboardPageState extends State<DashboardPage> {
  final repository = DashboardRepository(AppDatabase.instance);
  Future<Map<String, Object?>>? snapshotFuture;

  @override
  void initState() {
    super.initState();
    snapshotFuture = repository.getSnapshot(actor: widget.actor);
  }

  Future<void> refresh() async {
    final next = repository.getSnapshot(actor: widget.actor);
    setState(() => snapshotFuture = next);
    await next;
  }

  static String money(int paise) => '₹${(paise / 100).toStringAsFixed(2)}';

  static String dateTimeLabel(Object? raw) {
    if (raw is! int) return '—';
    final date = DateTime.fromMillisecondsSinceEpoch(raw).toLocal();
    final hour = date.hour % 12 == 0 ? 12 : date.hour % 12;
    return '${date.day.toString().padLeft(2, '0')}/${date.month.toString().padLeft(2, '0')}  $hour:${date.minute.toString().padLeft(2, '0')} ${date.hour >= 12 ? 'PM' : 'AM'}';
  }

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<Map<String, Object?>>(
      future: snapshotFuture,
      builder: (context, snapshot) {
        final data = snapshot.data;
        final recent = (data?['recent_orders'] as List<Map<String, Object?>>?) ?? [];
        final padding = MediaQuery.sizeOf(context).width >= 900 ? 28.0 : 16.0;
        return RefreshIndicator(
          onRefresh: refresh,
          child: ListView(
            physics: const AlwaysScrollableScrollPhysics(),
            padding: EdgeInsets.all(padding),
            children: [
              Row(children: [
                Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text('Restaurant overview', style: Theme.of(context).textTheme.headlineMedium?.copyWith(fontWeight: FontWeight.w800)),
                  const SizedBox(height: 4),
                  Text('Today at a glance • Local device data', style: Theme.of(context).textTheme.bodyMedium),
                ])),
                IconButton(tooltip: 'Refresh dashboard',
                  onPressed: snapshot.connectionState == ConnectionState.waiting ? null : refresh,
                  icon: const Icon(Icons.refresh)),
              ]),
              const SizedBox(height: 18),
              Text(
                'Quick access',
                style: Theme.of(context).textTheme.titleLarge?.copyWith(
                  fontWeight: FontWeight.w800,
                  color: const Color(0xFF3F315B),
                ),
              ),
              const SizedBox(height: 10),
              LayoutBuilder(builder: (context, constraints) {
                final columns = constraints.maxWidth >= 760
                    ? 4
                    : constraints.maxWidth >= 430
                        ? 3
                        : 2;
                final actions = <_DashboardAction>[
                  const _DashboardAction('Billing', 'Take orders and collect payments', Icons.point_of_sale_rounded, 1),
                  const _DashboardAction('Menu', 'Items, categories and modifiers', Icons.restaurant_menu_rounded, 2),
                  const _DashboardAction('Orders', 'Order history and bill closure', Icons.receipt_long_rounded, 3),
                  const _DashboardAction('Kitchen', 'KOT queue and preparation', Icons.soup_kitchen_rounded, 4),
                  const _DashboardAction('Tables', 'Floor and table operations', Icons.table_restaurant_rounded, 5),
                  const _DashboardAction('Reports', 'Sales and business summaries', Icons.analytics_rounded, 6),
                  const _DashboardAction('Inventory', 'Stock and ingredient control', Icons.inventory_2_rounded, 7),
                  const _DashboardAction('Settings', 'Restaurant and device settings', Icons.settings_rounded, 8),
                  const _DashboardAction('Payroll', 'Staff pay and attendance', Icons.account_balance_wallet_rounded, 10),
                  const _DashboardAction('Kiosk', 'Self-service ordering', Icons.storefront_rounded, 11),
                ];
                return GridView.builder(
                  shrinkWrap: true,
                  physics: const NeverScrollableScrollPhysics(),
                  itemCount: actions.length,
                  gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                    crossAxisCount: columns,
                    crossAxisSpacing: 10,
                    mainAxisSpacing: 10,
                    childAspectRatio: constraints.maxWidth < 430 ? 1.12 : 1.28,
                  ),
                  itemBuilder: (context, index) {
                    final action = actions[index];
                    return _DashboardActionCard(
                      action: action,
                      onTap: widget.onOpenPage == null
                          ? null
                          : () => widget.onOpenPage!(action.pageIndex),
                    );
                  },
                );
              }),
              const SizedBox(height: 22),
              if (snapshot.hasError)
                Card(child: Padding(padding: const EdgeInsets.all(16), child: Text('Could not load dashboard: ${snapshot.error}'))),
              if (snapshot.connectionState == ConnectionState.waiting && data == null)
                const Padding(padding: EdgeInsets.all(36), child: Center(child: CircularProgressIndicator())),
              if (data != null) ...[
                LayoutBuilder(builder: (context, constraints) {
                  final columns = constraints.maxWidth >= 900 ? 4 : constraints.maxWidth >= 520 ? 2 : 1;
                  return GridView.count(
                    crossAxisCount: columns, shrinkWrap: true,
                    physics: const NeverScrollableScrollPhysics(),
                    crossAxisSpacing: 12, mainAxisSpacing: 12,
                    childAspectRatio: columns == 1 ? 3.1 : 1.65,
                    children: [
                      if (widget.actor.can(PosPermission.viewSalesAmounts))
                        MetricCard(title: "Today's collected sales", icon: Icons.currency_rupee,
                          value: money(data['sales_paise'] as int), helper: 'Captured payments only'),
                      MetricCard(title: "Today's orders", icon: Icons.receipt_long,
                        value: '${data['order_count']}', helper: '${data['open_orders']} still open'),
                      MetricCard(title: 'Occupied tables', icon: Icons.table_restaurant,
                        value: '${data['occupied_tables']}', helper: 'Dine-in tables with active orders'),
                      MetricCard(title: 'Pending KOTs', icon: Icons.soup_kitchen_outlined,
                        value: '${data['pending_kots']}', helper: 'Queued or being prepared'),
                    ],
                  );
                }),
                const SizedBox(height: 22),
                Text('Recent orders', style: Theme.of(context).textTheme.titleLarge?.copyWith(fontWeight: FontWeight.bold)),
                const SizedBox(height: 8),
                Card(child: recent.isEmpty
                  ? const Padding(padding: EdgeInsets.all(20), child: Text('No orders have been placed yet.'))
                  : Column(children: [
                      for (var i = 0; i < recent.length; i++) ...[
                        if (i > 0) const Divider(height: 1),
                        ListTile(
                          leading: const CircleAvatar(child: Icon(Icons.receipt_long)),
                          title: Text('${recent[i]['order_number']}'),
                          subtitle: Text([
                            (recent[i]['order_type'] as String).replaceAll('_', ' '),
                            if (recent[i]['table_name'] != null) 'Table ${recent[i]['table_name']}',
                            (recent[i]['status'] as String).replaceAll('_', ' '),
                            dateTimeLabel(recent[i]['created_at_utc_ms']),
                          ].join(' • ')),
                          trailing: Column(mainAxisAlignment: MainAxisAlignment.center,
                            crossAxisAlignment: CrossAxisAlignment.end, children: [
                              if (widget.actor.can(PosPermission.viewSalesAmounts))
                                Text(money(recent[i]['total_paise'] as int),
                                  style: const TextStyle(fontWeight: FontWeight.bold)),
                              if (widget.actor.can(PosPermission.viewSalesAmounts))
                                Text((recent[i]['payment_status'] as String).replaceAll('_', ' '),
                                  style: Theme.of(context).textTheme.bodySmall),
                            ]),
                        ),
                      ],
                    ])),
                const SizedBox(height: 10),
                Text('Figures are from this device’s local database. Check the sync indicator before treating master-tablet reports as complete; unsupported or rejected events are not consolidated.',
                  style: Theme.of(context).textTheme.bodySmall),
              ],
            ],
          ),
        );
      },
    );
  }
}

class _DashboardAction {
  const _DashboardAction(this.title, this.subtitle, this.icon, this.pageIndex);
  final String title;
  final String subtitle;
  final IconData icon;
  final int pageIndex;
}

class _DashboardActionCard extends StatelessWidget {
  const _DashboardActionCard({required this.action, required this.onTap});
  final _DashboardAction action;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) => Card(
    clipBehavior: Clip.antiAlias,
    child: InkWell(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Container(
              width: 42,
              height: 42,
              decoration: BoxDecoration(
                color: const Color(0xFFEDE5FA),
                borderRadius: BorderRadius.circular(13),
              ),
              child: Icon(action.icon, color: const Color(0xFF624A91), size: 23),
            ),
            const SizedBox(height: 8),
            Text(
              action.title,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(
                fontWeight: FontWeight.w800,
                color: Color(0xFF35294B),
              ),
            ),
            Text(
              action.subtitle,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: Theme.of(context).textTheme.bodySmall?.copyWith(
                color: const Color(0xFF756B82),
                height: 1.2,
              ),
            ),
          ],
        ),
      ),
    ),
  );
}

class MetricCard extends StatelessWidget {
  const MetricCard({super.key, required this.title, required this.icon, required this.helper, required this.value});
  final String title;
  final IconData icon;
  final String helper;
  final String value;

  @override
  Widget build(BuildContext context) => Card(child: Padding(
    padding: const EdgeInsets.all(16),
    child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [
      Row(children: [Icon(icon, color: Theme.of(context).colorScheme.primary), const SizedBox(width: 8), Expanded(child: Text(title))]),
      Text(value, style: Theme.of(context).textTheme.headlineMedium?.copyWith(fontWeight: FontWeight.w800)),
      Text(helper, style: Theme.of(context).textTheme.bodySmall?.copyWith(color: Colors.black54)),
    ]),
  ));
}

class Milestone extends StatelessWidget {
  const Milestone({super.key, required this.label, this.complete = false});
  final String label;
  final bool complete;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 7),
    child: Row(children: [
      Icon(complete ? Icons.check_circle : Icons.radio_button_unchecked, size: 20, color: complete ? const Color(0xFF176B55) : Colors.black38),
      const SizedBox(width: 10),
      Expanded(child: Text(label)),
      if (complete) const Text('Done', style: TextStyle(color: Color(0xFF176B55), fontWeight: FontWeight.w600, fontSize: 12)),
    ]),
  );
}

class FeaturePlaceholder extends StatelessWidget {
  const FeaturePlaceholder({super.key, required this.title});
  final String title;

  @override
  Widget build(BuildContext context) => Center(child: Padding(
    padding: const EdgeInsets.all(24),
    child: Column(mainAxisSize: MainAxisSize.min, children: [
      const Icon(Icons.construction_outlined, size: 48),
      const SizedBox(height: 16),
      Text(title, style: Theme.of(context).textTheme.headlineSmall),
      const SizedBox(height: 8),
      const Text('This module will be enabled after its data model and workflows are implemented and tested.', textAlign: TextAlign.center),
    ]),
  ));
}
