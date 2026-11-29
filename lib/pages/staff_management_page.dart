// ignore: deprecated_member_use
import 'package:flutter/material.dart';

import '../data/app_database.dart';
import '../data/auth_repository.dart';

class StaffManagementPage extends StatefulWidget {
  const StaffManagementPage({super.key, required this.actor});
  final AuthSession actor;

  @override
  State<StaffManagementPage> createState() => _StaffManagementPageState();
}

class _StaffManagementPageState extends State<StaffManagementPage> {
  final auth = AuthRepository(AppDatabase.instance);
  List<Map<String, Object?>> staff = [];
  bool loading = true;
  String? error;

  @override
  void initState() {
    super.initState();
    load();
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
      if (mounted) setState(() { staff = rows; loading = false; });
    } catch (e) {
      if (mounted) setState(() { error = e.toString(); loading = false; });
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
).hasMatch(pin.text)) {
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
