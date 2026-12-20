import '../services/workspace_storage.dart';
// ignore: deprecated_member_use
import 'package:flutter/material.dart';

import '../services/cloud_pos_pairing_service.dart';
import '../services/cloud_terminal_secure_store.dart';

const _pairingCloudUrl = String.fromEnvironment('SUPABASE_URL');
const _pairingCloudKey = String.fromEnvironment('SUPABASE_PUBLISHABLE_KEY');

class CloudTerminalPairingPage extends StatefulWidget {
  const CloudTerminalPairingPage({super.key, required this.appRole});
  final String appRole;

  @override
  State<CloudTerminalPairingPage> createState() => _CloudTerminalPairingPageState();
}

class _CloudTerminalPairingPageState extends State<CloudTerminalPairingPage> {
  final _code = TextEditingController();
  final _store = CloudTerminalSecureStore();
  bool _busy = false;
  String? _message;
  String? _error;

  String get _role => switch (widget.appRole) {
    'billing' => 'billing',
    'server' => 'waiter',
    'kitchen' => 'kitchen',
    _ => 'unsupported',
  };

  Future<void> _claim() async {
    if (_pairingCloudUrl.isEmpty || _pairingCloudKey.isEmpty) {
      setState(() => _error = 'Cloud pairing is not configured in this build.');
      return;
    }
    if (_role == 'unsupported') {
      setState(() => _error = 'This application role cannot use companion pairing.');
      return;
    }
    setState(() { _busy = true; _error = null; _message = null; });
    final api = CloudPosPairingService(
      supabaseUrl: Uri.parse(_pairingCloudUrl),
      publishableKey: _pairingCloudKey,
    );
    try {
      final claimed = await api.claimPairingCode(_code.text, expectedAppRole: _role);
      if (claimed.appRole != _role) {
        throw const FormatException('The pairing code was created for a different terminal role.');
      }
      try {
        await WorkspaceStorage.checkPairing(claimed.restaurantId);
      } catch (_) {
        await api.abandonClaimedDevice(deviceId: claimed.deviceId, token: claimed.token);
        rethrow;
      }
      try {
        await _store.saveDeviceCredential(
          restaurantId: claimed.restaurantId,
          deviceId: claimed.deviceId,
          token: claimed.token,
          tokenVersion: claimed.tokenVersion,
        );
      } catch (storageError) {
        // A failed secure-store write must not leave an active credential
        // whose one-time token was never persisted on this terminal.
        try {
          await _store.clearDeviceCredential();
        } catch (_) {
          // Continue with server-side revocation even if local cleanup fails.
        }
        try {
          await api.abandonClaimedDevice(
            deviceId: claimed.deviceId,
            token: claimed.token,
          );
          throw StateError('Secure storage failed; the newly issued cloud credential was revoked. Please retry pairing.');
        } catch (cleanupError) {
          if (cleanupError is StateError &&
              cleanupError.message.toString().contains('credential was revoked')) {
            rethrow;
          }
          throw StateError('Secure storage failed and automatic credential revocation could not be confirmed. Ask the Master POS owner to revoke this device before retrying. Details: $storageError');
        }
      }
      if (mounted) {
        setState(() => _message = 'Cloud ${_role.toUpperCase()} terminal paired. Its credential is stored in encrypted device storage. LAN connection remains a separate setting.');
      }
    } catch (e) {
      if (mounted) setState(() => _error = e.toString());
    } finally {
      api.close();
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  void dispose() {
    _code.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Pair cloud terminal')),
    body: ListView(
      padding: const EdgeInsets.all(20),
      children: [
        const Icon(Icons.phonelink_ring_outlined, size: 48),
        const SizedBox(height: 12),
        Text('Pair this ${_role.toUpperCase()} terminal', style: Theme.of(context).textTheme.titleLarge),
        const SizedBox(height: 8),
        const Text('On Master POS, generate a one-time code for this terminal and enter it below. Codes expire after five minutes and can be used once.'),
        const SizedBox(height: 20),
        TextField(
          controller: _code,
          textCapitalization: TextCapitalization.characters,
          maxLength: 10,
          autocorrect: false,
          enableSuggestions: false,
          decoration: const InputDecoration(
            labelText: '10-character pairing code',
            border: OutlineInputBorder(),
          ),
        ),
        const SizedBox(height: 12),
        FilledButton.icon(
          onPressed: _busy ? null : _claim,
          icon: const Icon(Icons.link),
          label: Text(_busy ? 'Pairing…' : 'Pair this terminal'),
        ),
        if (_busy) const LinearProgressIndicator(),
        if (_message != null) Padding(
          padding: const EdgeInsets.only(top: 16),
          child: Text(_message!, style: TextStyle(color: Theme.of(context).colorScheme.primary)),
        ),
        if (_error != null) Padding(
          padding: const EdgeInsets.only(top: 16),
          child: Text(_error!, style: TextStyle(color: Theme.of(context).colorScheme.error)),
        ),
      ],
    ),
  );
}
