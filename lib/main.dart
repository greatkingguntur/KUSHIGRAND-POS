import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:supabase_flutter/supabase_flutter.dart' as sb;

// Flutter 3.50 deprecates the umbrella import; keep it until the stable
// Material UI package migration is complete for this app.
// ignore: deprecated_member_use
import 'package:flutter/material.dart';

import 'platform/web_auth_policy.dart';
import 'data/app_database.dart';
import 'data/auth_repository.dart';
import 'data/dashboard_repository.dart';
import 'data/sync_queue_repository.dart';
import 'pages/billing_page.dart';
import 'pages/menu_page.dart';
import 'pages/kitchen_page.dart';
import 'pages/dining_tables_page.dart';
import 'pages/orders_page.dart' show OrdersPage;
import 'pages/sales_reports_page.dart';
import 'pages/inventory_page.dart';
import 'pages/backup_management_page.dart';
import 'pages/staff_management_page.dart';
import 'pages/settings_hub_page.dart';
import 'pages/cloud_terminal_pairing_page.dart';
import 'services/cloud_sync_runtime.dart';
import 'services/terminal_sync_runtime.dart';
import 'services/terminal_background_sync.dart';
import 'services/terminal_connection_settings.dart';
import 'services/lan_sync_transport.dart';
import 'services/cloud_owner_auth_service.dart';

const String posAppMode = String.fromEnvironment('POS_APP', defaultValue: 'main');

const _savedLoginKey = 'funtastik.auth.saved_credentials.v1';
const _secureStorage = FlutterSecureStorage();

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await sb.Supabase.initialize(
    url: const String.fromEnvironment('SUPABASE_URL', defaultValue: 'https://fviuwzfjaajlcpmucoct.supabase.co'),
    publishableKey: const String.fromEnvironment('SUPABASE_ANON_KEY', defaultValue: 'sb_publishable_UeD1aXFZeJn18vaiQ54oUA_UqNwsMB'),
    authOptions: const sb.FlutterAuthClientOptions(authFlowType: sb.AuthFlowType.pkce),
  );
  await AppDatabase.instance.database;
  await TerminalBackgroundSyncScheduler.instance.initialize();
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
        colorScheme: ColorScheme.fromSeed(seedColor: const Color(0xFF176B55)),
        scaffoldBackgroundColor: const Color(0xFFF7F8F7),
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

class _AuthGateState extends State<AuthGate> {
  final auth = AuthRepository(AppDatabase.instance);
  final name = TextEditingController();
  final pin = TextEditingController();
  // Keep pairing inputs owned by AuthGate while the dialog route is mounted.
  final masterAddress = TextEditingController();
  final masterFingerprint = TextEditingController();
  final terminalDeviceId = TextEditingController();
  final pairingToken = TextEditingController();
  bool loading = true;
  bool submitting = false;
  bool setup = false;
  bool showPin = false;
  bool adminLogin = false;
  bool standaloneBilling = false;
  bool obscurePin = true;
  String? error;
  AuthSession? session;
  StreamSubscription<sb.AuthState>? _cloudAuthSubscription;

  @override
  void initState() {
    super.initState();
    _cloudAuthSubscription = sb.Supabase.instance.client.auth.onAuthStateChange.listen((event) {
      if (event.event == sb.AuthChangeEvent.signedIn && event.session != null) _completeCloudOwnerSignIn();
    });
    _load();
  }

  Future<void> _completeCloudOwnerSignIn() async {
    if (!mounted || submitting) return;
    setState(() { submitting = true; error = null; });
    try {
      final cloud = await CloudOwnerAuthService(AppDatabase.instance).resolveOwnerSession();
      if (mounted) setState(() { session = cloud; adminLogin = true; setup = false; submitting = false; });
    } catch (e) {
      if (mounted) setState(() { error = e.toString(); submitting = false; });
    }
  }

  Future<void> _signInWithGoogle() async {
    if (submitting) return;
    setState(() { submitting = true; error = null; });
    try {
      await CloudOwnerAuthService.startGoogleSignIn();
      if (mounted) setState(() { submitting = false; });
    } catch (e) {
      if (mounted) setState(() { submitting = false; error = e.toString(); });
    }
  }

  Future<void> _load() async {
    try {
      if (sb.Supabase.instance.client.auth.currentUser != null) {
        final cloudSession = await CloudOwnerAuthService(AppDatabase.instance).resolveOwnerSession();
        if (mounted) setState(() { session = cloudSession; adminLogin = true; setup = false; loading = false; });
        return;
      }
      // Browser POS is owner-admin only. Staff PIN accounts and LAN pairing
      // remain native terminal workflows; the browser authenticates via Google.
      if (WebAuthPolicy.requiresGoogleOwnerSignIn(isWeb: kIsWeb)) {
        if (mounted) {
          setState(() {
            adminLogin = true;
            setup = false;
            loading = false;
          });
        }
        return;
      }
      // Billing can be sold on its own: in that package it owns a local
      // staff directory. When paired, all staff authentication comes from Master.
      final connectionSettings = TerminalConnectionSettings();
      final config = posAppMode == 'main'
          ? null
          : await connectionSettings.read();
      if (posAppMode != 'main' && config == null) {
        final draft = await connectionSettings.readPairingDraft();
        if (draft != null) {
          masterAddress.text = draft['master_address'] ?? '';
          masterFingerprint.text = draft['fingerprint'] ?? '';
          terminalDeviceId.text = draft['device_id'] ?? '';
          pairingToken.text = draft['pairing_token'] ?? '';
        }
      }
      final isStandaloneBilling = posAppMode == 'billing' && config == null;
      final needsSetup = posAppMode == 'main' || isStandaloneBilling
          ? await auth.needsOwnerSetup()
          : false;

      // Credentials are stored only in Android/iOS encrypted secure storage.
      // Every launch re-authenticates against the local users table or Master
      // POS, so changed permissions/deactivated accounts are not trusted from
      // a stale in-memory snapshot.
      AuthSession? restored;
      final savedRaw = await _secureStorage.read(key: _savedLoginKey);
      if (savedRaw != null) {
        try {
          final saved = jsonDecode(savedRaw);
          // Keep the encrypted login across app closure and device restarts.
          // Only the explicit Sign out action deletes this saved credential.
          if (saved is Map<String, dynamic> &&
              saved['name'] is String && saved['pin'] is String) {
            final savedName = saved['name'] as String;
            final savedPin = saved['pin'] as String;
            if (posAppMode == 'main' || isStandaloneBilling) {
              restored = await auth.signIn(displayName: savedName, pin: savedPin);
            } else if (config != null) {
              final client = LanSyncClient(
                masterUri: config.masterUri,
                deviceId: config.deviceId,
                pairingToken: config.pairingToken,
                certificateFingerprint: config.certificateFingerprint,
              );
              try {
                restored = await client.authenticateStaff(
                  displayName: savedName,
                  pin: savedPin,
                );
              } finally {
                client.close(force: true);
              }
            }
            final requiredRole = switch (posAppMode) {
              'billing' => 'cashier',
              'server' => 'server',
              'kitchen' => 'kitchen',
              'main' => null,
              _ => 'unsupported',
            };
            if ((requiredRole != null && restored?.user.role != requiredRole &&
                    !(isStandaloneBilling && restored?.isOwner == true)) ||
                (posAppMode == 'main' && restored != null &&
                    !restored.isOwner && restored.user.role != 'manager')) {
              restored = null;
              await _secureStorage.delete(key: _savedLoginKey);
            }
          }
        } catch (_) {
          // A failed remote re-authentication can be a temporary network
          // outage. Keep encrypted credentials so the user can retry.
          restored = null;
        }
      }
      if (mounted) {
        setState(() {
          standaloneBilling = isStandaloneBilling;
          setup = needsSetup;
          adminLogin = needsSetup;
          session = restored;
          loading = false;
        });
      }
    } catch (e) {
      if (mounted) setState(() {
        error = e.toString();
        loading = false;
        if (WebAuthPolicy.requiresGoogleOwnerSignIn(isWeb: kIsWeb)) adminLogin = true;
      });
    }
  }

  void _continueToPin() {
    if (name.text.trim().isEmpty) {
      setState(() => error = 'Enter your staff name to continue.');
      return;
    }
    setState(() { showPin = true; error = null; });
  }

  Future<void> _submit() async {
    if (name.text.trim().isEmpty || !RegExp(r'^\d{4,8}$').hasMatch(pin.text)) {
      setState(() => error = 'Enter your name and a 4–8 digit PIN.');
      return;
    }
    setState(() { submitting = true; error = null; });
    try {
      AuthSession signedIn;
      final config = posAppMode == 'main'
          ? null
          : await TerminalConnectionSettings().read();
      final useLocalAccounts = posAppMode == 'main' ||
          (posAppMode == 'billing' && config == null);
      if (useLocalAccounts) {
        if (setup) await auth.bootstrapOwner(displayName: name.text, pin: pin.text);
        signedIn = await auth.signIn(displayName: name.text, pin: pin.text);
      } else {
        if (config == null) {
          throw const AuthException('Connect this POS to the Master POS before staff sign-in.');
        }
        final client = LanSyncClient(
          masterUri: config.masterUri,
          deviceId: config.deviceId,
          pairingToken: config.pairingToken,
          certificateFingerprint: config.certificateFingerprint,
        );
        try {
          signedIn = await client.authenticateStaff(displayName: name.text, pin: pin.text);
        } finally {
          client.close(force: true);
        }
      }

      // A role is bound to exactly one app. Custom permissions never allow a
      // staff account to cross into another terminal application.
      final requiredRole = switch (posAppMode) {
        'billing' => 'cashier',
        'server' => 'server',
        'kitchen' => 'kitchen',
        'main' => null,
        _ => throw const AuthException('This POS app has an unsupported application role.'),
      };
      final standaloneOwnerSetup = standaloneBilling && config == null && signedIn.isOwner;
      // The restaurant owner can administer every terminal app through Admin Login.
      // Staff accounts remain restricted to their assigned terminal role.
      final ownerAdminLogin = adminLogin && signedIn.isOwner;
      if (requiredRole != null && signedIn.user.role != requiredRole &&
          !standaloneOwnerSetup && !ownerAdminLogin) {
        final appLabel = switch (posAppMode) {
          'billing' => 'Billing POS (Cashier role)',
          'server' => 'Waiter POS (Server role)',
          'kitchen' => 'Kitchen POS (Kitchen role)',
          _ => 'this POS',
        };
        throw AuthException('This account has the “${signedIn.user.role}” role and cannot access $appLabel. Sign in with an account assigned the “$requiredRole” role.');
      }
      if (posAppMode == 'main' && !signedIn.isOwner && signedIn.user.role != 'manager') {
        throw const AuthException('Master POS access is restricted to Owner and Manager accounts. Use the POS app assigned to your staff role.');
      }
      if (adminLogin && !signedIn.isOwner) {
        throw const AuthException('This account does not have administrator access. Use Staff Login.');
      }
      if (!adminLogin && signedIn.isOwner) {
        throw const AuthException('Use Admin Login for the owner account.');
      }
      await _secureStorage.write(
        key: _savedLoginKey,
        value: jsonEncode({
          'name': name.text.trim(),
          'pin': pin.text,
        }),
      );
      if (mounted) setState(() { session = signedIn; submitting = false; });
    } catch (e) {
      if (mounted) setState(() { error = e.toString(); submitting = false; });
    }
  }

  Future<void> _pairUsingCloudCode() async {
    await Navigator.of(context).push(MaterialPageRoute<void>(
      builder: (_) => const CloudTerminalPairingPage(appRole: posAppMode),
    ));
  }

  Future<void> _savePairingDraft() async {
    await TerminalConnectionSettings().savePairingDraft(
      masterAddress: masterAddress.text,
      fingerprint: masterFingerprint.text,
      deviceId: terminalDeviceId.text,
      pairingToken: pairingToken.text,
    );
  }

  Future<void> _connectToMaster() async {
    final accepted = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Connect to Master POS'),
        content: SizedBox(
          width: 420,
          child: SingleChildScrollView(
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              const Text('Register this device in Master POS → Staff & permissions → Registered POS terminals. Enter the credentials shown there.'),
              const SizedBox(height: 12),
              TextField(controller: masterAddress, keyboardType: TextInputType.url,
                onChanged: (_) => _savePairingDraft(),
                decoration: const InputDecoration(labelText: 'Master HTTPS address', hintText: 'https://192.168.1.10:8765')),
              TextField(controller: masterFingerprint, onChanged: (_) => _savePairingDraft(),
                decoration: const InputDecoration(labelText: 'Master SHA-256 fingerprint')),
              TextField(controller: terminalDeviceId, onChanged: (_) => _savePairingDraft(),
                decoration: const InputDecoration(labelText: 'Terminal device ID')),
              TextField(controller: pairingToken, obscureText: true, onChanged: (_) => _savePairingDraft(),
                decoration: const InputDecoration(labelText: 'One-time pairing token')),
            ]),
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(dialogContext, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(dialogContext, true), child: const Text('Connect')),
        ],
      ),
    );
    if (accepted != true) {
      await _savePairingDraft();
      return;
    }
    try {
      await TerminalConnectionSettings().pair(
        database: AppDatabase.instance,
        masterAddress: masterAddress.text,
        certificateFingerprint: masterFingerprint.text,
        deviceId: terminalDeviceId.text,
        pairingToken: pairingToken.text,
      );
      await TerminalConnectionSettings().clearPairingDraft();
      await TerminalBackgroundSyncScheduler.instance.ensureScheduledIfPaired();
      if (mounted) {
        setState(() {
          standaloneBilling = false;
          adminLogin = false;
          setup = false;
          showPin = false;
          pin.clear();
          masterAddress.clear();
          masterFingerprint.clear();
          terminalDeviceId.clear();
          pairingToken.clear();
          error = 'Connected to Master POS. Sign in using a staff account created on the Master POS.';
        });
      }
    } catch (e) {
      if (mounted) setState(() => error = e.toString());
    }
  }

  @override
  void dispose() {
    _cloudAuthSubscription?.cancel();
    name.dispose();
    pin.dispose();
    masterAddress.dispose();
    masterFingerprint.dispose();
    terminalDeviceId.dispose();
    pairingToken.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (session != null) {
      return PosShell(
        session: session!,
        standaloneBilling: standaloneBilling,
        onSignOut: () async {
          await sb.Supabase.instance.client.auth.signOut();
          await _secureStorage.delete(key: _savedLoginKey);
          if (mounted) {
            setState(() {
              session = null;
              showPin = false;
              pin.clear();
            });
          }
        },
      );
    }
    if (loading) return const Scaffold(body: Center(child: CircularProgressIndicator()));

    // Keep the browser sign-in surface intentionally simple: no local PIN
    // creation, staff login, or native terminal pairing is exposed on Web.
    if (kIsWeb) {
      return Scaffold(
        body: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 440),
            child: Card(
              margin: const EdgeInsets.all(24),
              child: Padding(
                padding: const EdgeInsets.all(28),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Text(
                      'FUNTASTIK POS™',
                      textAlign: TextAlign.center,
                      style: Theme.of(context).textTheme.headlineSmall?.copyWith(
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                    const SizedBox(height: 12),
                    const Text(
                      'Sign in with your restaurant owner Google account to open your POS workspace.',
                      textAlign: TextAlign.center,
                    ),
                    if (error != null) ...[
                      const SizedBox(height: 16),
                      Text(
                        error!,
                        style: TextStyle(color: Theme.of(context).colorScheme.error),
                      ),
                    ],
                    const SizedBox(height: 24),
                    OutlinedButton.icon(
                      onPressed: submitting ? null : _signInWithGoogle,
                      icon: const Icon(Icons.g_mobiledata, size: 30, color: Color(0xFF4285F4)),
                      label: Text(submitting ? 'Connecting…' : 'Sign in with Google'),
                      style: OutlinedButton.styleFrom(
                        minimumSize: const Size.fromHeight(52),
                      ),
                    ),
                    if (submitting) ...[
                      const SizedBox(height: 16),
                      const Center(child: CircularProgressIndicator()),
                    ],
                  ],
                ),
              ),
            ),
          ),
        ),
      );
    }

    final width = MediaQuery.sizeOf(context).width;
    final compact = width < 420;
    final theme = Theme.of(context);
    const blue = Color(0xFF2476E8);

    if (adminLogin) {
      return Scaffold(
        body: Container(
          decoration: const BoxDecoration(gradient: LinearGradient(
            begin: Alignment.topCenter, end: Alignment.bottomCenter,
            colors: [Colors.white, Color(0xFFFDFEFF), Color(0xFFE7F0FF)],
            stops: [0, 0.55, 1],
          )),
          child: SafeArea(child: LayoutBuilder(builder: (context, constraints) =>
            SingleChildScrollView(
              padding: EdgeInsets.fromLTRB(compact ? 16 : 28, 28, compact ? 16 : 28, 24),
              child: ConstrainedBox(
                constraints: BoxConstraints(minHeight: constraints.maxHeight - 52),
                child: Center(child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 560),
                  child: Column(mainAxisAlignment: MainAxisAlignment.center, mainAxisSize: MainAxisSize.min, children: [
                    Padding(padding: const EdgeInsets.only(bottom: 42), child: Row(mainAxisAlignment: MainAxisAlignment.center, children: [
                      Container(width: 58, height: 58, decoration: BoxDecoration(
                        color: const Color(0xFFD83B55), borderRadius: BorderRadius.circular(17)),
                        child: const Icon(Icons.storefront_rounded, color: Colors.white, size: 36)),
                      const SizedBox(width: 12),
                      const Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                        Text('FUNTASTIK', style: TextStyle(fontSize: 17, height: 1.05, color: Color(0xFF252525), fontWeight: FontWeight.w500)),
                        Text('POS™', style: TextStyle(fontSize: 32, height: 1.05, color: Colors.black, fontWeight: FontWeight.w900)),
                      ]),
                    ])),
                    Card(color: Colors.white, elevation: 5, shadowColor: const Color(0x18000000),
                      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
                      child: Padding(padding: EdgeInsets.symmetric(horizontal: compact ? 22 : 40, vertical: compact ? 28 : 38),
                        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                          Text(setup ? 'Create Admin Account' : 'Admin Sign In',
                            style: const TextStyle(fontSize: 24, fontWeight: FontWeight.w700, color: Colors.black)),
                          const SizedBox(height: 12),
                          Text(setup ? 'Set up your restaurant owner account' : 'to access Admin Account',
                            style: const TextStyle(fontSize: 18, color: Color(0xFF242424))),
                          const SizedBox(height: 28),
                          TextField(controller: name, enabled: !showPin, textCapitalization: TextCapitalization.words,
                            textInputAction: TextInputAction.next,
                            decoration: InputDecoration(hintText: 'Admin name', contentPadding: const EdgeInsets.symmetric(horizontal: 18, vertical: 17),
                              border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
                              enabledBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(10), borderSide: const BorderSide(color: Color(0xFFDADADA))))),
                          if (showPin) ...[
                            const SizedBox(height: 14),
                            TextField(controller: pin, obscureText: obscurePin, keyboardType: TextInputType.number,
                              maxLength: 8, autofocus: true, textInputAction: TextInputAction.done,
                              onSubmitted: (_) { if (!submitting) _submit(); },
                              decoration: InputDecoration(hintText: setup ? 'Create 4–8 digit PIN' : 'Enter 4–8 digit PIN',
                                counterText: '', contentPadding: const EdgeInsets.symmetric(horizontal: 18, vertical: 17),
                                suffixIcon: IconButton(onPressed: () => setState(() => obscurePin = !obscurePin),
                                  icon: Icon(obscurePin ? Icons.visibility_outlined : Icons.visibility_off_outlined)),
                                border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)))),
                          ],
                          if (error != null) ...[const SizedBox(height: 12), Text(error!, style: TextStyle(color: theme.colorScheme.error))],
                          const SizedBox(height: 22),
                          SizedBox(height: 52, child: FilledButton(
                            style: FilledButton.styleFrom(backgroundColor: blue, foregroundColor: Colors.white,
                              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(9))),
                            onPressed: submitting ? null : (showPin ? _submit : _continueToPin),
                            child: submitting ? const SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white))
                              : Text(showPin ? (setup ? 'Create Admin Account' : 'Sign In') : 'Continue', style: const TextStyle(fontSize: 17)))),
                          if (!showPin) ...[
                            const SizedBox(height: 22),
                            const Row(children: [Expanded(child: Divider(color: Color(0xFFD9E0E8))),
                              Padding(padding: EdgeInsets.symmetric(horizontal: 12), child: Text('or', style: TextStyle(color: Color(0xFF9AA9B9)))),
                              Expanded(child: Divider(color: Color(0xFFD9E0E8)))]),
                            const SizedBox(height: 22),
                            OutlinedButton.icon(onPressed: submitting ? null : _signInWithGoogle, icon: const Icon(Icons.g_mobiledata, size: 30, color: Color(0xFF4285F4)),
                              label: const Text('Sign in with Google'),
                              style: OutlinedButton.styleFrom(minimumSize: const Size.fromHeight(52), disabledForegroundColor: Colors.black54,
                                side: const BorderSide(color: Color(0xFFDADADA)))),
                            const SizedBox(height: 22),
                            const Center(child: Text('Admin access for Funtastik POS™', style: TextStyle(fontSize: 15))),
                          ] else
                            TextButton(onPressed: () => setState(() { showPin = false; pin.clear(); error = null; }), child: const Text('Change admin name')),
                          TextButton(onPressed: () => setState(() { adminLogin = false; showPin = false; pin.clear(); error = null; }),
                            child: const Text('Staff Login')),
                        ]))),
                    const SizedBox(height: 34),
                    const Divider(color: blue, thickness: 1.4, indent: 20, endIndent: 20),
                    const SizedBox(height: 16),
                    const Text('© 2026 Funtastik POS™', textAlign: TextAlign.center,
                      style: TextStyle(fontSize: 15, fontWeight: FontWeight.w600)),
                    const SizedBox(height: 8),
                    const Text('Privacy     Terms & conditions', textAlign: TextAlign.center),
                  ]),
                )),
              ),
            ),
          )),
        ),
      );
    }

    // Staff retain the original single-screen name + PIN login.
    return Scaffold(
      body: SafeArea(child: Center(child: SingleChildScrollView(
        padding: EdgeInsets.all(compact ? 20 : 28),
        child: ConstrainedBox(constraints: const BoxConstraints(maxWidth: 440),
          child: Card(elevation: 2, clipBehavior: Clip.antiAlias,
            child: Padding(padding: EdgeInsets.all(compact ? 22 : 32),
              child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                Center(child: Container(width: 76, height: 76,
                  decoration: BoxDecoration(color: theme.colorScheme.primaryContainer, borderRadius: BorderRadius.circular(22)),
                  child: Icon(Icons.restaurant_menu_rounded, size: 42, color: theme.colorScheme.primary))),
                const SizedBox(height: 18),
                Text('Funtastik POS™', textAlign: TextAlign.center,
                  style: theme.textTheme.headlineSmall?.copyWith(fontWeight: FontWeight.w900, letterSpacing: 1.1)),
                const SizedBox(height: 6),
                Text('Staff sign in', textAlign: TextAlign.center,
                  style: theme.textTheme.bodyMedium?.copyWith(color: theme.colorScheme.onSurfaceVariant)),
                const SizedBox(height: 28),
                TextField(controller: name, textCapitalization: TextCapitalization.words,
                  textInputAction: TextInputAction.next, autofillHints: const [AutofillHints.username],
                  decoration: const InputDecoration(labelText: 'Staff name', hintText: 'Enter your registered name',
                    prefixIcon: Icon(Icons.person_outline), border: OutlineInputBorder())),
                const SizedBox(height: 16),
                TextField(controller: pin, obscureText: obscurePin, keyboardType: TextInputType.number,
                  textInputAction: TextInputAction.done, autofillHints: const [AutofillHints.password], maxLength: 8,
                  onSubmitted: (_) { if (!submitting) _submit(); },
                  decoration: InputDecoration(labelText: 'PIN', hintText: 'Enter 4–8 digit PIN',
                    prefixIcon: const Icon(Icons.lock_outline), border: const OutlineInputBorder(), counterText: '',
                    suffixIcon: IconButton(tooltip: obscurePin ? 'Show PIN' : 'Hide PIN',
                      onPressed: () => setState(() => obscurePin = !obscurePin),
                      icon: Icon(obscurePin ? Icons.visibility_outlined : Icons.visibility_off_outlined)))),
                if (error != null) ...[const SizedBox(height: 16), Text(error!, style: TextStyle(color: theme.colorScheme.error))],
                const SizedBox(height: 24),
                SizedBox(height: 52, child: FilledButton.icon(
                  onPressed: submitting ? null : _submit,
                  icon: submitting ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))
                    : const Icon(Icons.login),
                  label: Text(submitting ? 'Please wait…' : 'Sign in'))),
                if (posAppMode != 'main')
                  Align(alignment: Alignment.center, child: TextButton(
                    onPressed: submitting ? null : _connectToMaster,
                    child: const Text('Connect to Master POS'))),
                if (posAppMode != 'main')
                  Align(alignment: Alignment.center, child: TextButton(
                    onPressed: submitting ? null : _pairUsingCloudCode,
                    child: const Text('Pair using cloud code'))),
                Align(alignment: Alignment.center, child: TextButton(
                  onPressed: submitting ? null : () => setState(() {
                    adminLogin = true;
                    showPin = false;
                    pin.clear();
                    error = null;
                  }),
                  child: const Text('Admin Login'))),
              ]),
            ),
          ),
        ),
      ))),
    );
  }
}

class PosShell extends StatefulWidget {
  const PosShell({super.key, required this.session, required this.onSignOut, this.standaloneBilling = false});
  final AuthSession session;
  final VoidCallback onSignOut;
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
    _pageCache[0] = DashboardPage(actor: widget.session);
    TerminalSyncRuntime.instance.start();
    // WorkManager persists the schedule beyond this widget/app process.
    unawaited(TerminalBackgroundSyncScheduler.instance.ensureScheduledIfPaired());
  }

  Widget _pageAt(int index) {
    return _pageCache[index] ??= switch (index) {
      0 => DashboardPage(actor: widget.session),
      1 => BillingPage(actor: widget.session, refreshToken: _billingRefreshToken),
      2 => MenuPage(actor: widget.session),
      3 => OrdersPage(actor: widget.session),
      4 => KitchenPage(actor: widget.session),
      5 => DiningTablesPage(actor: widget.session),
      6 => SalesReportsPage(actor: widget.session),
      7 => InventoryPage(actor: widget.session),
      8 => SettingsHubPage(actor: widget.session, appRole: posAppMode),
      9 => BackupManagementPage(actor: widget.session),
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
  ];

  @override
  Widget build(BuildContext context) {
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
          const Icon(Icons.restaurant, size: 25),
          const SizedBox(width: 8),
          Flexible(child: Text(
            MediaQuery.sizeOf(context).width < 600 ? 'Funtastik POS™' : 'Funtastik POS™',
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(fontWeight: FontWeight.w800),
          )),
        ]),
        actions: [
          if (MediaQuery.sizeOf(context).width >= 600)
            Padding(padding: const EdgeInsets.symmetric(horizontal: 8), child: Center(child: Text(widget.session.user.displayName))),
          IconButton(tooltip: 'Sign out', onPressed: widget.onSignOut, icon: const Icon(Icons.logout)),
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
          IconButton(
            tooltip: 'Sign out',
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
          IconButton(
            tooltip: 'Sign out',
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
  const DashboardPage({super.key, required this.actor});
  final AuthSession actor;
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
