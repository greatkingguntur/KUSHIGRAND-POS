// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../data/app_database.dart';
import '../data/auth_repository.dart';
import '../data/device_repository.dart';
import '../services/master_sync_runtime.dart';
import '../services/terminal_connection_settings.dart';
import '../services/terminal_background_sync.dart';

class StaffManagementPage extends StatefulWidget {
  const StaffManagementPage({super.key, required this.actor});
  final AuthSession actor;

  @override
  State<StaffManagementPage> createState() => _StaffManagementPageState();
}

class _StaffManagementPageState extends State<StaffManagementPage> {
  final auth = AuthRepository(AppDatabase.instance);
  final devices = DeviceRepository(AppDatabase.instance);
  final terminalSettings = TerminalConnectionSettings();
  final masterAddressController = TextEditingController();
  final terminalIdController = TextEditingController();
  final pairingTokenController = TextEditingController();
  final certificateFingerprintController = TextEditingController();
  TerminalConnectionConfig? terminalConfig;
  bool terminalSetupBusy = false;
  List<RegisteredDevice> terminals = [];
  List<Map<String, Object?>> staff = [];
  bool loading = true;
  String? error;
  bool syncBusy = false;
  List<String> syncAddresses = MasterSyncRuntime.instance.addresses;

  @override
  void initState() {
    super.initState();
    load();
    loadTerminalConnection();
  }

  @override
  void dispose() {
    masterAddressController.dispose();
    terminalIdController.dispose();
    pairingTokenController.dispose();
    certificateFingerprintController.dispose();
    super.dispose();
  }

  Future<void> loadTerminalConnection() async {
    try {
      final config = await terminalSettings.read();
      if (!mounted) return;
      setState(() {
        terminalConfig = config;
        if (config != null) {
          masterAddressController.text = config.masterUri.toString();
          terminalIdController.text = config.deviceId;
          pairingTokenController.clear();
          certificateFingerprintController.text = config.certificateFingerprint;
        }
      });
    } catch (e) {
      if (mounted) setState(() => error = e.toString());
    }
  }

  Future<void> pairThisTerminal() async {
    setState(() => terminalSetupBusy = true);
    try {
      await terminalSettings.pair(
        database: AppDatabase.instance,
        masterAddress: masterAddressController.text,
        deviceId: terminalIdController.text,
        pairingToken: pairingTokenController.text,
        certificateFingerprint: certificateFingerprintController.text,
      );
      await TerminalBackgroundSyncScheduler.instance.schedule();
      final config = await terminalSettings.read();
      if (!mounted) return;
      setState(() => terminalConfig = config);
      pairingTokenController.clear();
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Terminal paired. Orders created on this device will use the registered terminal ID.')));
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(e.toString())));
    } finally {
      if (mounted) setState(() => terminalSetupBusy = false);
    }
  }

  Future<void> disconnectThisTerminal() async {
    setState(() => terminalSetupBusy = true);
    try {
      await terminalSettings.disconnect();
      await TerminalBackgroundSyncScheduler.instance.cancel();
      if (!mounted) return;
      setState(() => terminalConfig = null);
      masterAddressController.clear();
      terminalIdController.clear();
      pairingTokenController.clear();
      certificateFingerprintController.clear();
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Terminal credentials removed from secure storage.')));
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(e.toString())));
    } finally {
      if (mounted) setState(() => terminalSetupBusy = false);
    }
  }

  Future<void> load() async {
    setState(() { loading = true; error = null; });
    try {
      final rows = await (await AppDatabase.instance.database).query(
        'users',
        columns: ['id', 'display_name', 'role', 'is_active', 'created_at_utc_ms'],
        where: "role != 'owner'",
        orderBy: 'display_name COLLATE NOCASE',
      );
      final registered = await devices.getTerminals(actor: widget.actor);
      if (mounted) setState(() { staff = rows; terminals = registered; loading = false; });
    } catch (e) {
      if (mounted) setState(() { error = e.toString(); loading = false; });
    }
  }

  Future<void> toggleMasterSync() async {
    setState(() => syncBusy = true);
    try {
      if (MasterSyncRuntime.instance.isRunning) {
        await MasterSyncRuntime.instance.stop();
        if (mounted) setState(() => syncAddresses = const []);
      } else {
        final addresses = await MasterSyncRuntime.instance.start();
        if (mounted) setState(() => syncAddresses = addresses);
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(e.toString())));
      }
    } finally {
      if (mounted) setState(() => syncBusy = false);
    }
  }

  Future<void> addTerminal() async {
    final name = TextEditingController();
    String? validation;
    final result = await showDialog<({String deviceId, String pairingToken})?>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (dialogContext, setDialog) => AlertDialog(
          title: const Text('Register POS terminal'),
          content: SizedBox(
            width: 420,
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              const Text('Give this device a unique name, such as Counter 1 or Billing 2.'),
              const SizedBox(height: 12),
              TextField(
                controller: name,
                autofocus: true,
                textCapitalization: TextCapitalization.words,
                decoration: const InputDecoration(labelText: 'Device name'),
              ),
              if (validation != null)
                Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: Text(validation!, style: TextStyle(color: Theme.of(dialogContext).colorScheme.error)),
                ),
            ]),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(dialogContext), child: const Text('Cancel')),
            FilledButton(
              onPressed: () async {
                try {
                  final paired = await devices.registerTerminal(actor: widget.actor, deviceName: name.text);
                  if (dialogContext.mounted) Navigator.pop(dialogContext, paired);
                } catch (e) {
                  setDialog(() => validation = e.toString());
                }
              },
              child: const Text('Register device'),
            ),
          ],
        ),
      ),
    );
    name.dispose();
    if (result == null || !mounted) return;
    await load();
    if (!mounted) return;
    await showDialog<void>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Terminal registered'),
        content: SizedBox(
          width: 460,
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
            const Text('Save these credentials now. The pairing token is shown only once and cannot be recovered later. Enter the HTTPS master address, the master SHA-256 fingerprint shown above, the device ID and token on the terminal.'),
            const SizedBox(height: 12),
            const Text('Device ID', style: TextStyle(fontWeight: FontWeight.bold)),
            SelectableText(result.deviceId),
            const SizedBox(height: 8),
            const Text('Pairing token', style: TextStyle(fontWeight: FontWeight.bold)),
            SelectableText(result.pairingToken),
            const SizedBox(height: 12),
            OutlinedButton.icon(
              onPressed: () => Clipboard.setData(ClipboardData(text: 'device_id=${result.deviceId}\\npairing_token=${result.pairingToken}')),
              icon: const Icon(Icons.copy),
              label: const Text('Copy credentials'),
            ),
          ]),
        ),
        actions: [FilledButton(onPressed: () => Navigator.pop(dialogContext), child: const Text('I have saved it'))],
      ),
    );
  }

  Future<void> revokeTerminal(RegisteredDevice device) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Revoke terminal?'),
        content: Text('“${device.name}” will no longer be able to sync with this master tablet.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(dialogContext, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(dialogContext, true), child: const Text('Revoke')),
        ],
      ),
    );
    if (confirmed != true) return;
    try {
      await devices.revokeTerminal(actor: widget.actor, deviceId: device.id);
      await load();
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(e.toString())));
    }
  }

  Future<void> addStaff() async {
    final name = TextEditingController();
    final pin = TextEditingController();
    String role = 'cashier';
    final permissions = <PosPermission>{};
    String? validation;
    final created = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (dialogContext, setDialog) => AlertDialog(
          title: const Text('Create staff account'),
          content: SizedBox(
            width: 440,
            child: SingleChildScrollView(
              child: Column(mainAxisSize: MainAxisSize.min, children: [
                TextField(controller: name, textCapitalization: TextCapitalization.words,
                  decoration: const InputDecoration(labelText: 'Staff name')),
                TextField(controller: pin, obscureText: true, keyboardType: TextInputType.number,
                  decoration: const InputDecoration(labelText: 'PIN (4–8 digits)')),
                const SizedBox(height: 12),
                DropdownButtonFormField<String>(
                  initialValue: role,
                  decoration: const InputDecoration(labelText: 'Role'),
                  items: const [
                    DropdownMenuItem(value: 'manager', child: Text('Manager')),
                    DropdownMenuItem(value: 'cashier', child: Text('Cashier')),
                    DropdownMenuItem(value: 'kitchen', child: Text('Kitchen')),
                  ],
                  onChanged: (value) { if (value != null) setDialog(() => role = value); },
                ),
                const SizedBox(height: 12),
                const Align(alignment: Alignment.centerLeft,
                  child: Text('Additional permissions', style: TextStyle(fontWeight: FontWeight.w600))),
                ...PosPermission.values.where((p) => p != PosPermission.manageStaff).map((permission) =>
                  CheckboxListTile(
                    contentPadding: EdgeInsets.zero,
                    value: permissions.contains(permission),
                    title: Text(_permissionLabel(permission)),
                    onChanged: (checked) => setDialog(() {
                      if (checked == true) { permissions.add(permission); }
                      else { permissions.remove(permission); }
                    }),
                  )),
                if (validation != null) Align(
                  alignment: Alignment.centerLeft,
                  child: Text(validation!, style: TextStyle(color: Theme.of(dialogContext).colorScheme.error))),
              ]),
            ),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(dialogContext, false), child: const Text('Cancel')),
            FilledButton(onPressed: () async {
              if (name.text.trim().isEmpty || !RegExp(r'^\d{4,8}$').hasMatch(pin.text)) {
                setDialog(() => validation = 'Enter a name and a 4–8 digit PIN.');
                return;
              }
              try {
                await auth.createStaff(actor: widget.actor, displayName: name.text,
                  pin: pin.text, role: role, permissions: permissions);
                if (dialogContext.mounted) Navigator.pop(dialogContext, true);
              } catch (e) {
                setDialog(() => validation = e.toString());
              }
            }, child: const Text('Create account')),
          ],
        ),
      ),
    );
    name.dispose();
    pin.dispose();
    if (created == true) await load();
  }

  String _permissionLabel(PosPermission permission) => switch (permission) {
    PosPermission.manageStaff => 'Manage staff',
    PosPermission.manageMenu => 'Manage menu',
    PosPermission.managePricesAndTax => 'Change prices and GST',
    PosPermission.approveMenuItems => 'Approve imported menu items',
    PosPermission.deleteMenuItems => 'Delete menu items',
    PosPermission.manageInventory => 'Manage inventory and stock',
    PosPermission.manageKitchenStations => 'Manage kitchen stations and routing',
  };

  Future<void> editPermissions(Map<String, Object?> member) async {
    final userId = member['id'] as String;
    final db = await AppDatabase.instance.database;
    final rows = await db.query('user_permissions',
      columns: ['permission'], where: 'user_id = ? AND granted = 1', whereArgs: [userId]);
    final selected = <PosPermission>{
      for (final row in rows)
        for (final permission in PosPermission.values)
          if (permission.name == row['permission'] && permission != PosPermission.manageStaff)
            permission,
    };
    if (!mounted) return;
    final saved = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (dialogContext, setDialog) => AlertDialog(
          title: Text('Permissions — ${member['display_name']}'),
          content: SizedBox(
            width: 420,
            child: SingleChildScrollView(child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Text('Select the additional permissions this staff member needs.'),
                const SizedBox(height: 8),
                ...PosPermission.values.where((p) => p != PosPermission.manageStaff).map((permission) =>
                  CheckboxListTile(
                    contentPadding: EdgeInsets.zero,
                    value: selected.contains(permission),
                    title: Text(_permissionLabel(permission)),
                    onChanged: (checked) => setDialog(() {
                      if (checked == true) { selected.add(permission); }
                      else { selected.remove(permission); }
                    }),
                  )),
              ],
            )),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(dialogContext, false), child: const Text('Cancel')),
            FilledButton(onPressed: () async {
              try {
                await auth.updateStaffPermissions(
                  actor: widget.actor, userId: userId, permissions: selected);
                if (dialogContext.mounted) Navigator.pop(dialogContext, true);
              } catch (e) {
                if (dialogContext.mounted) {
                  ScaffoldMessenger.of(dialogContext).showSnackBar(SnackBar(content: Text(e.toString())));
                }
              }
            }, child: const Text('Save permissions')),
          ],
        ),
      ),
    );
    if (saved == true && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Staff permissions updated.')));
    }
  }

  Future<void> toggleActive(Map<String, Object?> member) async {
    final active = member['is_active'] == 1;
    try {
      await auth.setStaffActive(actor: widget.actor,
        userId: member['id'] as String, active: !active);
      await load();
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(e.toString())));
    }
  }

  @override
  Widget build(BuildContext context) {
    if (!widget.actor.isOwner) {
      return const Center(child: Text('Staff management is restricted to the restaurant owner.'));
    }
    return Padding(
      padding: const EdgeInsets.all(16),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          Expanded(child: Text('Staff & permissions',
            style: Theme.of(context).textTheme.headlineSmall)),
          FilledButton.icon(onPressed: addStaff,
            icon: const Icon(Icons.person_add_alt_1), label: const Text('Add staff')),
        ]),
        const SizedBox(height: 8),
        const Text('New staff accounts start with no additional permissions. Changes are recorded in the audit log.'),
        const SizedBox(height: 12),
        Card(child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Row(children: [
              const Icon(Icons.lan_outlined),
              const SizedBox(width: 8),
              Expanded(child: Text('Master LAN sync', style: Theme.of(context).textTheme.titleMedium)),
              if (MasterSyncRuntime.instance.isRunning)
                const Chip(label: Text('Listening'), avatar: Icon(Icons.circle, size: 10, color: Colors.green)),
            ]),
            const SizedBox(height: 6),
            const Text('Start this listener on the dedicated master tablet. Paired terminals on the same trusted restaurant Wi-Fi/LAN can send orders and payments to it.'),
            if (syncAddresses.isNotEmpty) ...[
              const SizedBox(height: 8),
              for (final address in syncAddresses)
                SelectableText('https://$address:${MasterSyncRuntime.instance.port ?? 8765}'),
              if (MasterSyncRuntime.instance.certificateFingerprint != null) ...[
                const SizedBox(height: 8),
                const Text('Master SHA-256 certificate fingerprint', style: TextStyle(fontWeight: FontWeight.bold)),
                SelectableText(MasterSyncRuntime.instance.certificateFingerprint!),
                OutlinedButton.icon(
                  onPressed: () => Clipboard.setData(ClipboardData(
                    text: MasterSyncRuntime.instance.certificateFingerprint!)),
                  icon: const Icon(Icons.copy), label: const Text('Copy fingerprint')),
              ],
            ],
            const SizedBox(height: 8),
            Align(alignment: Alignment.centerRight, child: OutlinedButton.icon(
              onPressed: syncBusy ? null : toggleMasterSync,
              icon: syncBusy
                ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2))
                : Icon(MasterSyncRuntime.instance.isRunning ? Icons.stop : Icons.play_arrow),
              label: Text(MasterSyncRuntime.instance.isRunning ? 'Stop master listener' : 'Start master listener'),
            )),
            const Text('TLS encrypts traffic. Share the SHA-256 fingerprint with each terminal and verify it before pairing. Keep this master tablet secure and on the restaurant LAN.',
              style: TextStyle(fontSize: 12)),
          ]),
        )),

        const SizedBox(height: 12),
        Card(child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Row(children: [
              const Icon(Icons.phonelink_ring),
              const SizedBox(width: 8),
              Expanded(child: Text('Connect this device to a master tablet',
                style: Theme.of(context).textTheme.titleMedium)),
              if (terminalConfig != null)
                const Chip(label: Text('Paired'), avatar: Icon(Icons.verified, size: 16)),
            ]),
            const SizedBox(height: 6),
            const Text('On the master tablet, start Master LAN sync and register this terminal. Enter the HTTPS master address, its SHA-256 certificate fingerprint, device ID and one-time pairing token below. Credentials and the fingerprint are stored in encrypted device storage, not SQLite.'),
            const SizedBox(height: 10),
            TextField(controller: masterAddressController,
              decoration: const InputDecoration(labelText: 'Master address', hintText: 'https://192.168.1.10:8765'),
              keyboardType: TextInputType.url),
            const SizedBox(height: 8),
            TextField(controller: certificateFingerprintController,
              decoration: const InputDecoration(labelText: 'Master SHA-256 certificate fingerprint')),
            const SizedBox(height: 8),
            TextField(controller: terminalIdController,
              decoration: const InputDecoration(labelText: 'Terminal device ID')),
            const SizedBox(height: 8),
            TextField(controller: pairingTokenController, obscureText: true,
              decoration: const InputDecoration(labelText: 'One-time pairing token')),
            const SizedBox(height: 10),
            Row(mainAxisAlignment: MainAxisAlignment.end, children: [
              if (terminalConfig != null)
                TextButton(onPressed: terminalSetupBusy ? null : disconnectThisTerminal,
                  child: const Text('Disconnect')),
              const SizedBox(width: 8),
              FilledButton.icon(
                onPressed: terminalSetupBusy ? null : pairThisTerminal,
                icon: terminalSetupBusy
                  ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2))
                  : const Icon(Icons.link),
                label: Text(terminalConfig == null ? 'Test & pair terminal' : 'Update connection'),
              ),
            ]),
            if (terminalConfig != null)
              const Text('Connection details are saved securely. While the app is open, supported queued events are sent about every 30 seconds. Android also schedules background delivery at a minimum 15-minute interval when a network is available; the OS may defer it for battery or device policy. Force-stopping the app pauses scheduled work until it is opened again.',
                style: TextStyle(fontSize: 12, color: Colors.green)),
          ]),
        )),
        const SizedBox(height: 12),
        Card(
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Row(children: [
                const Icon(Icons.devices_other),
                const SizedBox(width: 8),
                Expanded(child: Text('Registered POS terminals', style: Theme.of(context).textTheme.titleMedium)),
                FilledButton.icon(
                  onPressed: addTerminal,
                  icon: const Icon(Icons.add),
                  label: const Text('Register terminal'),
                ),
              ]),
              const SizedBox(height: 6),
              const Text('Register each additional phone or tablet here. Pairing credentials are generated securely and the token is displayed only once.'),
              if (terminals.isEmpty)
                const Padding(
                  padding: EdgeInsets.only(top: 12),
                  child: Text('No terminals registered yet.'),
                )
              else
                ...terminals.map((device) => ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: Icon(device.isActive ? Icons.devices : Icons.phonelink_erase,
                    color: device.isActive ? Colors.green : Colors.grey),
                  title: Text(device.name),
                  subtitle: Text(device.isActive ? 'Active • ID: ${device.id.substring(0, 8)}…' : 'Revoked'),
                  trailing: device.isActive
                    ? TextButton(onPressed: () => revokeTerminal(device), child: const Text('Revoke'))
                    : const Chip(label: Text('Revoked')),
                )),
            ]),
          ),
        ),
        const SizedBox(height: 12),
        Expanded(child: loading
          ? const Center(child: CircularProgressIndicator())
          : error != null ? Center(child: Text(error!))
          : staff.isEmpty ? const Center(child: Text('No staff accounts created yet.'))
          : ListView.builder(itemCount: staff.length, itemBuilder: (context, index) {
              final member = staff[index];
              final active = member['is_active'] == 1;
              return Card(child: ListTile(
                leading: CircleAvatar(child: Text((member['display_name'] as String).characters.first.toUpperCase())),
                title: Text(member['display_name'] as String),
                subtitle: Text('${member['role']} • ${active ? 'Active' : 'Deactivated'}'),
                trailing: Wrap(
                  spacing: 4,
                  children: [
                    IconButton(
                      tooltip: 'Edit permissions',
                      onPressed: () => editPermissions(member),
                      icon: const Icon(Icons.admin_panel_settings_outlined),
                    ),
                    TextButton(
                      onPressed: () => toggleActive(member),
                      child: Text(active ? 'Deactivate' : 'Reactivate'),
                    ),
                  ],
                ),
              ));
            })),
      ]),
    );
  }
}
