// ignore: deprecated_member_use
import 'package:flutter/material.dart';

import '../widgets/pos_responsive.dart';

import '../data/auth_repository.dart';
import 'printer_settings_page.dart';
import 'kitchen_station_management_page.dart';
import 'staff_management_page.dart';
import 'restaurant_profile_page.dart';
import 'cloud_terminal_setup_page.dart';
import 'sync_health_page.dart';

class SettingsHubPage extends StatelessWidget {
  const SettingsHubPage({super.key, required this.actor, this.appRole = 'main'});

  final AuthSession actor;
  final String appRole;

  @override
  Widget build(BuildContext context) {
    final canManage = ['owner', 'manager'].contains(actor.user.role);
    final canManageStations = actor.can(PosPermission.manageKitchenStations);
    return ListView(
      padding: EdgeInsets.all(PosResponsive.pagePadding(context)),
      children: [
        Text('Settings', style: Theme.of(context).textTheme.headlineMedium),
        const SizedBox(height: 8),
        const Text('Manage restaurant staff, connected terminals and receipt printers.'),
        const SizedBox(height: 16),
        if (!canManage)
          const Padding(
            padding: EdgeInsets.only(top: 8),
            child: Text('Only owners and managers can open these settings.'),
          ),
        Card(
          child: ListTile(
            leading: const Icon(Icons.store_mall_directory_outlined),
            title: const Text('Restaurant profile and operating modes'),
            subtitle: const Text('Configure restaurant type, order workflows, tax display and enabled POS modules.'),
            trailing: const Icon(Icons.chevron_right),
            enabled: actor.isOwner,
            onTap: actor.isOwner
                ? () => Navigator.of(context).push(MaterialPageRoute<void>(
                      builder: (_) => RestaurantProfilePage(actor: actor),
                    ))
                : null,
          ),
        ),
        Card(
          child: ListTile(
            leading: const Icon(Icons.cloud_sync_outlined),
            title: const Text('Cloud POS setup'),
            subtitle: const Text('Connect this terminal to a cloud restaurant and securely enroll this installation.'),
            trailing: const Icon(Icons.chevron_right),
            enabled: canManage,
            onTap: canManage
                ? () => Navigator.of(context).push(MaterialPageRoute<void>(
                      builder: (_) => CloudTerminalSetupPage(actor: actor, appRole: appRole),
                    ))
                : null,
          ),
        ),
        Card(
          child: ListTile(
            leading: const Icon(Icons.monitor_heart_outlined),
            title: const Text('Sync health and recovery'),
            subtitle: const Text('Inspect pending, failed and rejected events, check connectivity and safely retry reviewed failures.'),
            trailing: const Icon(Icons.chevron_right),
            enabled: canManage,
            onTap: canManage
                ? () => Navigator.of(context).push(MaterialPageRoute<void>(
                      builder: (_) => SyncHealthPage(actor: actor),
                    ))
                : null,
          ),
        ),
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
            leading: const Icon(Icons.soup_kitchen_outlined),
            title: const Text('Kitchen stations and routing'),
            subtitle: const Text('Create stations and assign menu items to kitchen stations.'),
            trailing: const Icon(Icons.chevron_right),
            enabled: canManageStations,
            onTap: canManageStations
                ? () => Navigator.of(context).push(MaterialPageRoute<void>(
                      builder: (_) => KitchenStationManagementPage(actor: actor),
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
      ],
    );
  }
}
