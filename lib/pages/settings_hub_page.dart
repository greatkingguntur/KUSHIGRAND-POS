// ignore: deprecated_member_use
import 'package:flutter/material.dart';

import '../data/auth_repository.dart';
import 'printer_settings_page.dart';
import 'staff_management_page.dart';

class SettingsHubPage extends StatelessWidget {
  const SettingsHubPage({super.key, required this.actor});

  final AuthSession actor;

  @override
  Widget build(BuildContext context) {
    final canManage = ['owner', 'manager'].contains(actor.user.role);
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        Text('Settings', style: Theme.of(context).textTheme.headlineMedium),
        const SizedBox(height: 8),
        const Text('Manage restaurant staff, connected terminals and receipt printers.'),
        const SizedBox(height: 16),
        Card(
          child: ListTile(
            leading: const Icon(Icons.people_alt_outlined),
            title: const Text('Staff and terminals'),
            subtitle: const Text('Manage staff accounts, registered devices and LAN synchronization.'),
            trailing: const Icon(Icons.chevron_right),
            enabled: canManage,
            onTap: canManage
                ? () => Navigator.of(context).push(MaterialPageRoute<void>(
                      builder: (_) => StaffManagementPage(actor: actor),
                    ))
                : null,
          ),
        ),
        Card(
          child: ListTile(
            leading: const Icon(Icons.print_outlined),
            title: const Text('Thermal printers'),
            subtitle: const Text('Configure Bluetooth or LAN printers and print a test ticket.'),
            trailing: const Icon(Icons.chevron_right),
            enabled: canManage,
            onTap: canManage
                ? () => Navigator.of(context).push(MaterialPageRoute<void>(
                      builder: (_) => PrinterSettingsPage(actor: actor),
                    ))
                : null,
          ),
        ),
        if (!canManage)
          const Padding(
            padding: EdgeInsets.only(top: 8),
            child: Text('Only owners and managers can open these settings.'),
          ),
      ],
    );
  }
}
