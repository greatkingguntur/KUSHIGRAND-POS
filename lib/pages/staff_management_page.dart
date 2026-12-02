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
      final db = await AppDatabase.instance.database;
      final rows = await db.rawQuery('''
        SELECT u.id, u.display_name,
               COALESCE(r.role, u.role) AS role,
               u.is_active, u.created_at_utc_ms
        FROM users u
        LEFT JOIN staff_role_overrides r ON r.user_id = u.id
        WHERE u.role != 'owner'
        ORDER BY u.display_name COLLATE NOCASE
      ''');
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
    bool creating = false;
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
                InputDecorator(
                  decoration: const InputDecoration(
                    labelText: 'Role',
                    border: OutlineInputBorder(),
                    contentPadding: EdgeInsets.symmetric(horizontal: 12, vertical: 4),
                  ),
                  child: DropdownButtonHideUnderline(
                    child: DropdownButton<String>(
                      value: role,
                      isExpanded: true,
                      items: const [
                        DropdownMenuItem(value: 'manager', child: Text('Manager')),
                        DropdownMenuItem(value: 'cashier', child: Text('Cashier')),
                        DropdownMenuItem(value: 'server', child: Text('Server')),
                        DropdownMenuItem(value: 'kitchen', child: Text('Kitchen')),
                      ],
                      onChanged: creating ? null : (value) {
                        if (value != null) setDialog(() => role = value);
                      },
                    ),
                  ),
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
            FilledButton(
              onPressed: creating ? null : () async {
                if (name.text.trim().isEmpty || !RegExp(r'^\d{4,8}).hasMatch(pin.text)) {
                  setDialog(() => validation = 'Enter a name and a 4–8 digit PIN.');
                  return;
                }
                setDialog(() { creating = true; validation = null; });
                try {
                  await auth.createStaff(
                    actor: widget.actor,
                    displayName: name.text,
                    pin: pin.text,
                    role: role,
                    permissions: permissions,
                  );
                  if (dialogContext.mounted) Navigator.pop(dialogContext, true);
                } catch (e) {
                  if (dialogContext.mounted) {
                    setDialog(() { creating = false; validation = e.toString(); });
                  }
                }
              },
              child: Text(creating ? 'Creating…' : 'Create account'),
            ),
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
    PosPermission.takeOrders => 'Take and edit customer orders',
    PosPermission.viewOrders => 'View order status and history',
    PosPermission.viewTables => 'View tables and occupancy',
    PosPermission.manageTables => 'Create, edit and deactivate tables',
    PosPermission.sendKitchenOrders => 'Send orders to kitchen (KOT)',
    PosPermission.viewBillAmounts => 'View bill amounts and collect payments',
    PosPermission.viewSalesAmounts => 'View business sales totals and financial reports',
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
    final theme = Theme.of(context);
    return LayoutBuilder(builder: (context, constraints) {
      final compact = constraints.maxWidth < 600;
      return ListView(
        padding: EdgeInsets.fromLTRB(compact ? 12 : 20, compact ? 12 : 20, compact ? 12 : 20, 32),
        children: [
          Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 900),
              child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Wrap(
                  alignment: WrapAlignment.spaceBetween,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  spacing: 12,
                  runSpacing: 10,
                  children: [
                    Text('Staff & permissions', style: theme.textTheme.headlineSmall),
                    FilledButton.icon(
                      onPressed: addStaff,
                      icon: const Icon(Icons.person_add_alt_1),
                      label: const Text('Add staff'),
                    ),
                  ],
                ),
                const SizedBox(height: 6),
                Text(
                  'Manage staff accounts, roles and access to POS features.',
                  style: theme.textTheme.bodyMedium?.copyWith(color: theme.colorScheme.onSurfaceVariant),
                ),
                const SizedBox(height: 16),
                Card(
                  clipBehavior: Clip.antiAlias,
                  child: ExpansionTile(
                    initiallyExpanded: false,
                    leading: const Icon(Icons.lan_outlined),
                    title: const Text('Master LAN sync'),
                    subtitle: Text(MasterSyncRuntime.instance.isRunning
                        ? 'Listener is running'
                        : 'Configure this tablet as the restaurant master'),
                    trailing: MasterSyncRuntime.instance.isRunning
                        ? const Chip(label: Text('Listening'))
                        : null,
                    childrenPadding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
                    children: [
                      const Align(
                        alignment: Alignment.centerLeft,
                        child: Text('Run the secure listener on the dedicated master tablet. Paired terminals on the same trusted restaurant network can send orders and payments.'),
                      ),
                      if (syncAddresses.isNotEmpty) ...[
                        const SizedBox(height: 12),
                        for (final address in syncAddresses)
                          SelectableText('https://$address:${MasterSyncRuntime.instance.port ?? 8765}'),
                        if (MasterSyncRuntime.instance.certificateFingerprint != null) ...[
                          const SizedBox(height: 10),
                          const Align(
                            alignment: Alignment.centerLeft,
                            child: Text('SHA-256 certificate fingerprint', style: TextStyle(fontWeight: FontWeight.w600)),
                          ),
                          SelectableText(MasterSyncRuntime.instance.certificateFingerprint!),
                          Align(
                            alignment: Alignment.centerLeft,
                            child: OutlinedButton.icon(
                              onPressed: () => Clipboard.setData(ClipboardData(
                                  text: MasterSyncRuntime.instance.certificateFingerprint!)),
                              icon: const Icon(Icons.copy),
                              label: const Text('Copy fingerprint'),
                            ),
                          ),
                        ],
                      ],
                      Align(
                        alignment: Alignment.centerRight,
                        child: FilledButton.tonalIcon(
                          onPressed: syncBusy ? null : toggleMasterSync,
                          icon: syncBusy
                              ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2))
                              : Icon(MasterSyncRuntime.instance.isRunning ? Icons.stop : Icons.play_arrow),
                          label: Text(MasterSyncRuntime.instance.isRunning ? 'Stop listener' : 'Start master listener'),
                        ),
                      ),
                      const Text('Traffic is TLS-encrypted. Verify the master fingerprint on every terminal before pairing.',
                          style: TextStyle(fontSize: 12)),
                    ],
                  ),
                ),
                const SizedBox(height: 10),
                Card(
                  clipBehavior: Clip.antiAlias,
                  child: ExpansionTile(
                    leading: const Icon(Icons.phonelink_setup),
                    title: const Text('Connect this device to a master'),
                    subtitle: Text(terminalConfig == null ? 'Pair this tablet as a terminal' : 'This device is paired'),
                    trailing: terminalConfig == null
                        ? null
                        : const Icon(Icons.verified, color: Colors.green),
                    childrenPadding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
                    children: [
                      const Align(
                        alignment: Alignment.centerLeft,
                        child: Text('Register this device on the master tablet, then enter the connection details below. Credentials are stored in encrypted device storage.'),
                      ),
                      const SizedBox(height: 12),
                      TextField(
                        controller: masterAddressController,
                        decoration: const InputDecoration(labelText: 'Master HTTPS address', hintText: 'https://192.168.1.10:8765'),
                        keyboardType: TextInputType.url,
                      ),
                      const SizedBox(height: 10),
                      TextField(
                        controller: certificateFingerprintController,
                        decoration: const InputDecoration(labelText: 'Master SHA-256 fingerprint'),
                      ),
                      const SizedBox(height: 10),
                      TextField(
                        controller: terminalIdController,
                        decoration: const InputDecoration(labelText: 'Terminal device ID'),
                      ),
                      const SizedBox(height: 10),
                      TextField(
                        controller: pairingTokenController,
                        obscureText: true,
                        decoration: const InputDecoration(labelText: 'One-time pairing token'),
                      ),
                      const SizedBox(height: 12),
                      Wrap(
                        alignment: WrapAlignment.end,
                        spacing: 8,
                        runSpacing: 8,
                        children: [
                          if (terminalConfig != null)
                            OutlinedButton(
                              onPressed: terminalSetupBusy ? null : disconnectThisTerminal,
                              child: const Text('Disconnect'),
                            ),
                          FilledButton.icon(
                            onPressed: terminalSetupBusy ? null : pairThisTerminal,
                            icon: terminalSetupBusy
                                ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2))
                                : const Icon(Icons.link),
                            label: Text(terminalConfig == null ? 'Test & pair' : 'Update connection'),
                          ),
                        ],
                      ),
                      if (terminalConfig != null) ...[
                        const SizedBox(height: 8),
                        const Align(
                          alignment: Alignment.centerLeft,
                          child: Text('Queued events sync while the app is open approximately every 30 seconds. Android background delivery may be deferred by the operating system.',
                              style: TextStyle(fontSize: 12)),
                        ),
                      ],
                    ],
                  ),
                ),
                const SizedBox(height: 10),
                Card(
                  clipBehavior: Clip.antiAlias,
                  child: ExpansionTile(
                    leading: const Icon(Icons.devices_other),
                    title: const Text('Registered POS terminals'),
                    subtitle: Text('${terminals.where((device) => device.isActive).length} active • ${terminals.length} total'),
                    childrenPadding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
                    children: [
                      Align(
                        alignment: Alignment.centerRight,
                        child: FilledButton.tonalIcon(
                          onPressed: addTerminal,
                          icon: const Icon(Icons.add),
                          label: const Text('Register terminal'),
                        ),
                      ),
                      if (terminals.isEmpty)
                        const Padding(
                          padding: EdgeInsets.all(12),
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
                    ],
                  ),
                ),
                const SizedBox(height: 18),
                Row(
                  children: [
                    Expanded(child: Text('Staff accounts', style: theme.textTheme.titleLarge)),
                    Text('${staff.length}', style: theme.textTheme.titleMedium?.copyWith(color: theme.colorScheme.onSurfaceVariant)),
                  ],
                ),
                const SizedBox(height: 8),
                if (loading)
                  const Padding(
                    padding: EdgeInsets.all(28),
                    child: Center(child: CircularProgressIndicator()),
                  )
                else if (error != null)
                  Card(child: Padding(padding: const EdgeInsets.all(16), child: Text(error!)))
                else if (staff.isEmpty)
                  Card(
                    child: Padding(
                      padding: const EdgeInsets.all(24),
                      child: Column(
                        children: [
                          const Icon(Icons.group_outlined, size: 36),
                          const SizedBox(height: 8),
                          const Text('No staff accounts yet'),
                          const SizedBox(height: 4),
                          const Text('Add staff members and assign only the access they need.'),
                          const SizedBox(height: 12),
                          FilledButton.icon(
                            onPressed: addStaff,
                            icon: const Icon(Icons.person_add_alt_1),
                            label: const Text('Add first staff member'),
                          ),
                        ],
                      ),
                    ),
                  )
                else
                  ...staff.map((member) {
                    final active = member['is_active'] == 1;
                    final name = member['display_name'] as String;
                    return Card(
                      margin: const EdgeInsets.only(bottom: 8),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(vertical: 4),
                        child: ListTile(
                          leading: CircleAvatar(
                            child: Text(name.isEmpty ? '?' : name.characters.first.toUpperCase()),
                          ),
                          title: Text(name, maxLines: 1, overflow: TextOverflow.ellipsis),
                          subtitle: Text('${member['role']} • ${active ? 'Active' : 'Deactivated'}'),
                          trailing: PopupMenuButton<String>(
                            tooltip: 'Staff actions',
                            onSelected: (value) {
                              if (value == 'permissions') editPermissions(member);
                              if (value == 'status') toggleActive(member);
                            },
                            itemBuilder: (_) => [
                              const PopupMenuItem(value: 'permissions', child: Text('Edit permissions')),
                              PopupMenuItem(value: 'status', child: Text(active ? 'Deactivate' : 'Reactivate')),
                            ],
                          ),
                        ),
                      ),
                    );
                  }),
                const SizedBox(height: 24),
              ],
              ),
            ),
          ),
        ],
      );
    });
  }

}
).hasMatch(pin.text)) {
                  setDialog(() => validation = 'Enter a name and a 4–8 digit PIN.');
                  return;
                }
                setDialog(() { creating = true; validation = null; });
                try {
                  await auth.createStaff(
                    actor: widget.actor,
                    displayName: name.text,
                    pin: pin.text,
                    role: role,
                    permissions: permissions,
                  );
                  if (dialogContext.mounted) Navigator.pop(dialogContext, true);
                } catch (e) {
                  if (dialogContext.mounted) {
                    setDialog(() { creating = false; validation = e.toString(); });
                  }
                }
              },
              child: Text(creating ? 'Creating…' : 'Create account'),
            ),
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
    PosPermission.takeOrders => 'Take and edit customer orders',
    PosPermission.viewOrders => 'View order status and history',
    PosPermission.viewTables => 'View tables and occupancy',
    PosPermission.manageTables => 'Create, edit and deactivate tables',
    PosPermission.sendKitchenOrders => 'Send orders to kitchen (KOT)',
    PosPermission.viewBillAmounts => 'View bill amounts and collect payments',
    PosPermission.viewSalesAmounts => 'View business sales totals and financial reports',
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
    final theme = Theme.of(context);
    return LayoutBuilder(builder: (context, constraints) {
      final compact = constraints.maxWidth < 600;
      return ListView(
        padding: EdgeInsets.fromLTRB(compact ? 12 : 20, compact ? 12 : 20, compact ? 12 : 20, 32),
        children: [
          Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 900),
              child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Wrap(
                  alignment: WrapAlignment.spaceBetween,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  spacing: 12,
                  runSpacing: 10,
                  children: [
                    Text('Staff & permissions', style: theme.textTheme.headlineSmall),
                    FilledButton.icon(
                      onPressed: addStaff,
                      icon: const Icon(Icons.person_add_alt_1),
                      label: const Text('Add staff'),
                    ),
                  ],
                ),
                const SizedBox(height: 6),
                Text(
                  'Manage staff accounts, roles and access to POS features.',
                  style: theme.textTheme.bodyMedium?.copyWith(color: theme.colorScheme.onSurfaceVariant),
                ),
                const SizedBox(height: 16),
                Card(
                  clipBehavior: Clip.antiAlias,
                  child: ExpansionTile(
                    initiallyExpanded: false,
                    leading: const Icon(Icons.lan_outlined),
                    title: const Text('Master LAN sync'),
                    subtitle: Text(MasterSyncRuntime.instance.isRunning
                        ? 'Listener is running'
                        : 'Configure this tablet as the restaurant master'),
                    trailing: MasterSyncRuntime.instance.isRunning
                        ? const Chip(label: Text('Listening'))
                        : null,
                    childrenPadding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
                    children: [
                      const Align(
                        alignment: Alignment.centerLeft,
                        child: Text('Run the secure listener on the dedicated master tablet. Paired terminals on the same trusted restaurant network can send orders and payments.'),
                      ),
                      if (syncAddresses.isNotEmpty) ...[
                        const SizedBox(height: 12),
                        for (final address in syncAddresses)
                          SelectableText('https://$address:${MasterSyncRuntime.instance.port ?? 8765}'),
                        if (MasterSyncRuntime.instance.certificateFingerprint != null) ...[
                          const SizedBox(height: 10),
                          const Align(
                            alignment: Alignment.centerLeft,
                            child: Text('SHA-256 certificate fingerprint', style: TextStyle(fontWeight: FontWeight.w600)),
                          ),
                          SelectableText(MasterSyncRuntime.instance.certificateFingerprint!),
                          Align(
                            alignment: Alignment.centerLeft,
                            child: OutlinedButton.icon(
                              onPressed: () => Clipboard.setData(ClipboardData(
                                  text: MasterSyncRuntime.instance.certificateFingerprint!)),
                              icon: const Icon(Icons.copy),
                              label: const Text('Copy fingerprint'),
                            ),
                          ),
                        ],
                      ],
                      Align(
                        alignment: Alignment.centerRight,
                        child: FilledButton.tonalIcon(
                          onPressed: syncBusy ? null : toggleMasterSync,
                          icon: syncBusy
                              ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2))
                              : Icon(MasterSyncRuntime.instance.isRunning ? Icons.stop : Icons.play_arrow),
                          label: Text(MasterSyncRuntime.instance.isRunning ? 'Stop listener' : 'Start master listener'),
                        ),
                      ),
                      const Text('Traffic is TLS-encrypted. Verify the master fingerprint on every terminal before pairing.',
                          style: TextStyle(fontSize: 12)),
                    ],
                  ),
                ),
                const SizedBox(height: 10),
                Card(
                  clipBehavior: Clip.antiAlias,
                  child: ExpansionTile(
                    leading: const Icon(Icons.phonelink_setup),
                    title: const Text('Connect this device to a master'),
                    subtitle: Text(terminalConfig == null ? 'Pair this tablet as a terminal' : 'This device is paired'),
                    trailing: terminalConfig == null
                        ? null
                        : const Icon(Icons.verified, color: Colors.green),
                    childrenPadding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
                    children: [
                      const Align(
                        alignment: Alignment.centerLeft,
                        child: Text('Register this device on the master tablet, then enter the connection details below. Credentials are stored in encrypted device storage.'),
                      ),
                      const SizedBox(height: 12),
                      TextField(
                        controller: masterAddressController,
                        decoration: const InputDecoration(labelText: 'Master HTTPS address', hintText: 'https://192.168.1.10:8765'),
                        keyboardType: TextInputType.url,
                      ),
                      const SizedBox(height: 10),
                      TextField(
                        controller: certificateFingerprintController,
                        decoration: const InputDecoration(labelText: 'Master SHA-256 fingerprint'),
                      ),
                      const SizedBox(height: 10),
                      TextField(
                        controller: terminalIdController,
                        decoration: const InputDecoration(labelText: 'Terminal device ID'),
                      ),
                      const SizedBox(height: 10),
                      TextField(
                        controller: pairingTokenController,
                        obscureText: true,
                        decoration: const InputDecoration(labelText: 'One-time pairing token'),
                      ),
                      const SizedBox(height: 12),
                      Wrap(
                        alignment: WrapAlignment.end,
                        spacing: 8,
                        runSpacing: 8,
                        children: [
                          if (terminalConfig != null)
                            OutlinedButton(
                              onPressed: terminalSetupBusy ? null : disconnectThisTerminal,
                              child: const Text('Disconnect'),
                            ),
                          FilledButton.icon(
                            onPressed: terminalSetupBusy ? null : pairThisTerminal,
                            icon: terminalSetupBusy
                                ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2))
                                : const Icon(Icons.link),
                            label: Text(terminalConfig == null ? 'Test & pair' : 'Update connection'),
                          ),
                        ],
                      ),
                      if (terminalConfig != null) ...[
                        const SizedBox(height: 8),
                        const Align(
                          alignment: Alignment.centerLeft,
                          child: Text('Queued events sync while the app is open approximately every 30 seconds. Android background delivery may be deferred by the operating system.',
                              style: TextStyle(fontSize: 12)),
                        ),
                      ],
                    ],
                  ),
                ),
                const SizedBox(height: 10),
                Card(
                  clipBehavior: Clip.antiAlias,
                  child: ExpansionTile(
                    leading: const Icon(Icons.devices_other),
                    title: const Text('Registered POS terminals'),
                    subtitle: Text('${terminals.where((device) => device.isActive).length} active • ${terminals.length} total'),
                    childrenPadding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
                    children: [
                      Align(
                        alignment: Alignment.centerRight,
                        child: FilledButton.tonalIcon(
                          onPressed: addTerminal,
                          icon: const Icon(Icons.add),
                          label: const Text('Register terminal'),
                        ),
                      ),
                      if (terminals.isEmpty)
                        const Padding(
                          padding: EdgeInsets.all(12),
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
                    ],
                  ),
                ),
                const SizedBox(height: 18),
                Row(
                  children: [
                    Expanded(child: Text('Staff accounts', style: theme.textTheme.titleLarge)),
                    Text('${staff.length}', style: theme.textTheme.titleMedium?.copyWith(color: theme.colorScheme.onSurfaceVariant)),
                  ],
                ),
                const SizedBox(height: 8),
                if (loading)
                  const Padding(
                    padding: EdgeInsets.all(28),
                    child: Center(child: CircularProgressIndicator()),
                  )
                else if (error != null)
                  Card(child: Padding(padding: const EdgeInsets.all(16), child: Text(error!)))
                else if (staff.isEmpty)
                  Card(
                    child: Padding(
                      padding: const EdgeInsets.all(24),
                      child: Column(
                        children: [
                          const Icon(Icons.group_outlined, size: 36),
                          const SizedBox(height: 8),
                          const Text('No staff accounts yet'),
                          const SizedBox(height: 4),
                          const Text('Add staff members and assign only the access they need.'),
                          const SizedBox(height: 12),
                          FilledButton.icon(
                            onPressed: addStaff,
                            icon: const Icon(Icons.person_add_alt_1),
                            label: const Text('Add first staff member'),
                          ),
                        ],
                      ),
                    ),
                  )
                else
                  ...staff.map((member) {
                    final active = member['is_active'] == 1;
                    final name = member['display_name'] as String;
                    return Card(
                      margin: const EdgeInsets.only(bottom: 8),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(vertical: 4),
                        child: ListTile(
                          leading: CircleAvatar(
                            child: Text(name.isEmpty ? '?' : name.characters.first.toUpperCase()),
                          ),
                          title: Text(name, maxLines: 1, overflow: TextOverflow.ellipsis),
                          subtitle: Text('${member['role']} • ${active ? 'Active' : 'Deactivated'}'),
                          trailing: PopupMenuButton<String>(
                            tooltip: 'Staff actions',
                            onSelected: (value) {
                              if (value == 'permissions') editPermissions(member);
                              if (value == 'status') toggleActive(member);
                            },
                            itemBuilder: (_) => [
                              const PopupMenuItem(value: 'permissions', child: Text('Edit permissions')),
                              PopupMenuItem(value: 'status', child: Text(active ? 'Deactivate' : 'Reactivate')),
                            ],
                          ),
                        ),
                      ),
                    );
                  }),
                const SizedBox(height: 24),
              ],
              ),
            ),
          ),
        ],
      );
    });
  }

}
