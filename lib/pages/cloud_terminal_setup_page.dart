// ignore: deprecated_member_use
import 'package:flutter/material.dart';

import '../data/auth_repository.dart';
import '../services/cloud_owner_onboarding_service.dart';
import '../services/cloud_pos_device_enrollment_service.dart';
import '../services/cloud_pos_pairing_service.dart';
import '../services/cloud_terminal_secure_store.dart';
import '../services/cloud_sync_runtime.dart';

const _cloudUrl = String.fromEnvironment('SUPABASE_URL');
const _cloudKey = String.fromEnvironment('SUPABASE_PUBLISHABLE_KEY');

class CloudTerminalSetupPage extends StatefulWidget {
  const CloudTerminalSetupPage({super.key, required this.actor, required this.appRole});
  final AuthSession actor;
  final String appRole;

  @override
  State<CloudTerminalSetupPage> createState() => _CloudTerminalSetupPageState();
}

class _CloudTerminalSetupPageState extends State<CloudTerminalSetupPage> {
  final _email = TextEditingController();
  final _password = TextEditingController();
  final _restaurant = TextEditingController();
  final _deviceName = TextEditingController();
  final _store = CloudTerminalSecureStore();
  CloudOwnerSession? _session;
  List<CloudRestaurant> _restaurants = const [];
  String? _restaurantId;
  StoredCloudDeviceCredential? _device;
  String? _deviceBlockReason;
  String _pairingRole = 'billing';
  CloudPosPairingCode? _pairingCode;
  bool _busy = false;
  bool _loading = true;
  String? _message;
  String? _error;

  bool get _configured => _cloudUrl.isNotEmpty && _cloudKey.isNotEmpty;
  bool get _canManage => widget.actor.isOwner || widget.actor.user.role == 'manager';
  String get _role => switch (widget.appRole) {
    'main' => 'master',
    'billing' => 'billing',
    'server' => 'waiter',
    'kitchen' => 'kitchen',
    _ => 'unsupported',
  };

  CloudOwnerOnboardingService _ownerApi() => CloudOwnerOnboardingService(
    supabaseUrl: Uri.parse(_cloudUrl), publishableKey: _cloudKey);
  CloudPosDeviceEnrollmentService _deviceApi() => CloudPosDeviceEnrollmentService(
    supabaseUrl: Uri.parse(_cloudUrl), publishableKey: _cloudKey);

  @override
  void initState() {
    super.initState();
    _deviceName.text = switch (_role) {
      'master' => 'Master POS',
      'billing' => 'Billing POS',
      'waiter' => 'Waiter POS',
      'kitchen' => 'Kitchen POS',
      _ => 'POS terminal',
    };
    _restore();
  }

  Future<void> _restore() async {
    if (!_configured || !_canManage) {
      if (mounted) {
        setState(() => _loading = false);
      }
      return;
    }
    try {
      final saved = await _store.readOwnerCredentials();
      if (saved != null) {
        final api = _ownerApi();
        try {
          final session = await api.refreshSession(saved.refreshToken);
          await _store.saveOwnerCredentials(
            refreshToken: session.refreshToken, userId: session.userId, email: session.email);
          await _loadRestaurants(session);
        } finally { api.close(); }
      }
      final device = await _store.readDeviceCredential();
      final blockReason = await _store.readDeviceCredentialBlockReason();
      if (mounted) {
        setState(() {
          _device = device;
          _deviceBlockReason = blockReason;
          _loading = false;
        });
      }
    } catch (e) {
      if (mounted) setState(() { _error = 'Could not restore cloud session. Sign in again. $e'; _loading = false; });
    }
  }

  Future<void> _loadRestaurants(CloudOwnerSession session) async {
    final api = _ownerApi();
    try {
      final rows = await api.listRestaurants(session);
      if (!mounted) return;
      setState(() {
        _session = session;
        _restaurants = rows;
        if (_restaurantId == null || !rows.any((r) => r.id == _restaurantId)) {
          _restaurantId = rows.isEmpty ? null : rows.first.id;
        }
      });
    } finally { api.close(); }
  }

  Future<void> _signIn() async {
    setState(() { _busy = true; _error = null; _message = null; });
    final api = _ownerApi();
    try {
      final session = await api.signIn(email: _email.text, password: _password.text);
      await _store.saveOwnerCredentials(
        refreshToken: session.refreshToken, userId: session.userId, email: session.email);
      await _loadRestaurants(session);
      if (mounted) {
        setState(() => _message = 'Cloud owner account connected.');
      }
    } catch (e) {
      if (mounted) {
        setState(() => _error = e.toString());
      }
    } finally {
      api.close();
      if (mounted) {
        setState(() => _busy = false);
      }
    }
  }

  Future<void> _createRestaurant() async {
    final session = _session;
    if (session == null) return;
    setState(() { _busy = true; _error = null; });
    final api = _ownerApi();
    try {
      final id = await api.createRestaurant(session: session, restaurantName: _restaurant.text);
      await _loadRestaurants(session);
      if (mounted) {
        setState(() {
          _restaurantId = id;
          _message = 'Restaurant created. Platform approval and subscription activation are required before terminal enrollment.';
        });
      }
    } catch (e) {
      if (mounted) setState(() => _error = e.toString());
    } finally {
      api.close();
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _createPairingCode() async {
    final session = _session;
    final restaurantId = _restaurantId;
    if (session == null || restaurantId == null) return;
    if (_role != 'master') {
      setState(() => _error = 'Only the Master POS can create companion pairing codes.');
      return;
    }
    setState(() { _busy = true; _error = null; _message = null; _pairingCode = null; });
    final api = CloudPosPairingService(
      supabaseUrl: Uri.parse(_cloudUrl),
      publishableKey: _cloudKey,
    );
    try {
      final pairing = await api.createPairingCode(
        session: session,
        restaurantId: restaurantId,
        appRole: _pairingRole,
        displayName: switch (_pairingRole) {
          'billing' => 'Billing POS',
          'waiter' => 'Waiter POS',
          _ => 'Kitchen POS',
        },
        platform: 'android',
      );
      if (mounted) {
        setState(() {
          _pairingCode = pairing;
          _message = 'Share this code only with the intended terminal. It expires in five minutes and can be used once.';
        });
      }
    } catch (e) {
      if (mounted) setState(() => _error = e.toString());
    } finally {
      api.close();
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _enroll() async {
    final session = _session;
    final restaurantId = _restaurantId;
    if (session == null || restaurantId == null) return;
    if (_role == 'unsupported') {
      setState(() => _error = 'Unsupported POS_APP build role.');
      return;
    }
    setState(() { _busy = true; _error = null; _message = null; });
    final api = _deviceApi();
    try {
      final id = await api.registerDevice(
        session: session, restaurantId: restaurantId,
        displayName: _deviceName.text, appRole: _role, platform: 'android');
      final activated = await api.activateDevice(
        session: session, restaurantId: restaurantId, deviceId: id);
      if (!activated) {
        throw StateError('Terminal activation was rejected. Check platform approval, subscription entitlements and Master terminal requirements.');
      }
      final credential = await api.issueCredential(
        session: session, restaurantId: restaurantId, deviceId: id);
      try {
        await _store.saveDeviceCredential(
          restaurantId: restaurantId, deviceId: id,
          token: credential.token, tokenVersion: credential.tokenVersion);
      } catch (_) {
        await api.revokeCredential(session: session, restaurantId: restaurantId, deviceId: id);
        rethrow;
      }
      final saved = await _store.readDeviceCredential();
      if (mounted) {
        setState(() {
          _device = saved;
          _deviceBlockReason = null;
          _message = 'This ${_role.toUpperCase()} terminal is enrolled. Its credential is stored securely on this device.';
        });
      }
    } catch (e) {
      if (mounted) setState(() => _error = e.toString());
    } finally {
      api.close();
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _signOut() async {
    await _store.clearOwnerCredentials();
    if (mounted) {
      setState(() {
        _session = null; _restaurants = const []; _restaurantId = null;
        _message = 'Cloud owner session signed out. Terminal credential retained.';
      });
    }
  }

  Future<void> _retryCloudAccess() async {
    await _store.clearDeviceCredentialBlock();
    if (!mounted) return;
    setState(() {
      _deviceBlockReason = null;
      _message = 'Cloud access check resumed. The terminal will verify its current server-side status.';
    });
    await CloudSyncRuntime.instance.syncNow();
  }

  Future<void> _removeLocalCredential() async {
    await _store.clearDeviceCredential();
    if (mounted) {
      setState(() {
        _device = null;
        _deviceBlockReason = null;
        _message = 'Local credential removed. Revoke the server credential before disposing of this terminal.';
      });
    }
  }

  @override
  void dispose() {
    _email.dispose(); _password.dispose(); _restaurant.dispose(); _deviceName.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (!_canManage) return const Scaffold(body: Center(child: Text('Only owners and managers can manage cloud terminals.')));
    return Scaffold(
      appBar: AppBar(title: const Text('Cloud POS setup')),
      body: _loading ? const Center(child: CircularProgressIndicator()) : ListView(
        padding: const EdgeInsets.all(16),
        children: [
          const Text('Connect this POS installation to your cloud restaurant. Existing LAN synchronization is unchanged.'),
          const SizedBox(height: 12),
          if (!_configured)
            const Card(child: Padding(
              padding: EdgeInsets.all(16),
              child: Text('Cloud setup is not configured in this build. Rebuild with SUPABASE_URL and SUPABASE_PUBLISHABLE_KEY dart-defines.')))
          else if (_session == null) ...[
            TextField(controller: _email, keyboardType: TextInputType.emailAddress,
              decoration: const InputDecoration(labelText: 'Cloud owner email')),
            TextField(controller: _password, obscureText: true,
              decoration: const InputDecoration(labelText: 'Cloud account password')),
            const SizedBox(height: 12),
            FilledButton(onPressed: _busy ? null : _signIn,
              child: Text(_busy ? 'Connecting…' : 'Connect cloud account')),
          ] else ...[
            Card(child: ListTile(
              leading: const Icon(Icons.cloud_done_outlined),
              title: Text(_session!.email),
              subtitle: const Text('Cloud owner connected'),
              trailing: TextButton(onPressed: _signOut, child: const Text('Sign out')))),
            if (_restaurants.isEmpty) ...[
              const Text('No cloud restaurant is linked to this account.'),
              TextField(controller: _restaurant, decoration: const InputDecoration(labelText: 'Restaurant name')),
              FilledButton(onPressed: _busy ? null : _createRestaurant, child: const Text('Create cloud restaurant')),
            ] else ...[
              DropdownButtonFormField<String>(
                initialValue: _restaurantId,
                decoration: const InputDecoration(labelText: 'Cloud restaurant'),
                items: _restaurants.map((r) => DropdownMenuItem(
                  value: r.id, child: Text('${r.name} • ${r.status}'))).toList(),
                onChanged: _busy ? null : (v) => setState(() => _restaurantId = v)),
              const SizedBox(height: 12),
              TextField(controller: _deviceName, maxLength: 80,
                decoration: const InputDecoration(labelText: 'Terminal name')),
              Text('This installation role: ${_role.toUpperCase()}'),
              if (_role == 'master') ...[
                const Divider(height: 28),
                Text('Pair a separate terminal', style: Theme.of(context).textTheme.titleMedium),
                DropdownButtonFormField<String>(
                  initialValue: _pairingRole,
                  decoration: const InputDecoration(labelText: 'Companion terminal'),
                  items: const [
                    DropdownMenuItem(value: 'billing', child: Text('Billing POS')),
                    DropdownMenuItem(value: 'waiter', child: Text('Waiter POS')),
                    DropdownMenuItem(value: 'kitchen', child: Text('Kitchen POS')),
                  ],
                  onChanged: _busy ? null : (value) {
                    if (value != null) setState(() { _pairingRole = value; _pairingCode = null; });
                  },
                ),
                const SizedBox(height: 8),
                OutlinedButton.icon(
                  onPressed: _busy ? null : _createPairingCode,
                  icon: const Icon(Icons.qr_code_2),
                  label: const Text('Generate one-time pairing code'),
                ),
                if (_pairingCode != null)
                  Card(child: Padding(
                    padding: const EdgeInsets.all(16),
                    child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      const Text('One-time pairing code'),
                      const SizedBox(height: 8),
                      SelectableText(_pairingCode!.code,
                        style: Theme.of(context).textTheme.headlineMedium?.copyWith(
                          letterSpacing: 3, fontWeight: FontWeight.bold)),
                      const SizedBox(height: 6),
                      Text('For ${_pairingCode!.appRole.toUpperCase()} • Expires ${_pairingCode!.expiresAt.toLocal()}'),
                      const Text('This code is shown once. Do not share it with another restaurant or terminal.'),
                    ]),
                  )),
              ],
              FilledButton.icon(
                onPressed: _busy || _device != null ? null : _enroll,
                icon: const Icon(Icons.phonelink_setup),
                label: Text(_busy ? 'Enrolling…' : 'Enroll this device')),
            ],
            if (_deviceBlockReason != null)
              Card(
                color: Theme.of(context).colorScheme.errorContainer,
                child: Padding(
                  padding: const EdgeInsets.all(16),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Text('Cloud access is blocked for this terminal. Check that the device is active and its enrolling account still has restaurant access. If access has been restored, retry below. If the credential was revoked, remove the local credential and enroll or pair this terminal again.'),
                      const SizedBox(height: 8),
                      OutlinedButton.icon(
                        onPressed: _busy ? null : _retryCloudAccess,
                        icon: const Icon(Icons.refresh),
                        label: const Text('Retry cloud connection'),
                      ),
                    ],
                  ),
                ),
              ),
            if (_device != null)
              Card(child: ListTile(
                leading: const Icon(Icons.verified_user_outlined),
                title: const Text('Credential stored securely'),
                subtitle: Text('Device ID: ${_device!.deviceId}\nToken version: ${_device!.tokenVersion}'),
                isThreeLine: true,
                trailing: IconButton(
                  tooltip: 'Remove local credential',
                  onPressed: _busy ? null : _removeLocalCredential,
                  icon: const Icon(Icons.delete_outline)))),
          ],
          if (_busy) const LinearProgressIndicator(),
          if (_message != null) Padding(
            padding: const EdgeInsets.only(top: 12),
            child: Text(_message!, style: TextStyle(color: Theme.of(context).colorScheme.primary))),
          if (_error != null) Padding(
            padding: const EdgeInsets.only(top: 12),
            child: Text(_error!, style: TextStyle(color: Theme.of(context).colorScheme.error))),
        ],
      ),
    );
  }
}
