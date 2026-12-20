// ignore: deprecated_member_use
import 'package:flutter/material.dart';

import '../data/auth_repository.dart';
import 'ingredient_recipe_page.dart';
import 'inventory_page.dart';
import 'kiosk_page.dart';
import 'payroll_page.dart';
import 'purchase_management_page.dart';
import 'staff_management_page.dart';

/// Android entry point for restaurant business-management workflows.
/// Each destination uses the same repositories and tenant-scoped actor as POS.
class BusinessManagementPage extends StatelessWidget {
  const BusinessManagementPage({super.key, required this.actor});
  final AuthSession actor;

  void _open(BuildContext context, Widget page) {
    Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => page));
  }

  @override
  Widget build(BuildContext context) {
    final canManageStaff = actor.can(PosPermission.manageStaff);
    final canManageInventory = actor.can(PosPermission.manageInventory);
    final owner = actor.isOwner;
    final entries = <_ManagementEntry>[
      _ManagementEntry(
        title: 'Inventory and stock',
        subtitle: 'Stock levels, low-stock alerts and manual adjustments',
        icon: Icons.inventory_2_outlined,
        enabled: canManageInventory,
        onTap: () => _open(context, InventoryPage(actor: actor)),
      ),
      _ManagementEntry(
        title: 'Ingredients and recipes',
        subtitle: 'Ingredient catalogue, recipe definitions and consumption',
        icon: Icons.restaurant_menu_outlined,
        enabled: canManageInventory,
        onTap: () => _open(context, IngredientRecipePage(actor: actor)),
      ),
      _ManagementEntry(
        title: 'Suppliers and purchases',
        subtitle: 'Supplier records, purchase receiving and stock intake',
        icon: Icons.local_shipping_outlined,
        enabled: canManageInventory,
        onTap: () => _open(context, PurchaseManagementPage(actor: actor)),
      ),
      _ManagementEntry(
        title: 'Staff and payroll',
        subtitle: 'Staff accounts, roles, attendance and payroll records',
        icon: Icons.groups_outlined,
        enabled: canManageStaff,
        onTap: () => _open(context, StaffManagementPage(actor: actor)),
      ),
      _ManagementEntry(
        title: 'Payroll workspace',
        subtitle: 'Review payroll information and staff payment records',
        icon: Icons.account_balance_wallet_outlined,
        enabled: canManageStaff,
        onTap: () => _open(context, PayrollPage(actor: actor)),
      ),
      _ManagementEntry(
        title: 'Self-service kiosk',
        subtitle: 'Customer ordering, menu customisation and order status',
        icon: Icons.tablet_android_outlined,
        enabled: actor.can(PosPermission.takeOrders) || owner,
        onTap: () => _open(context, KioskPage(actor: actor)),
      ),
    ];

    return ListView(
      padding: const EdgeInsets.all(20),
      children: [
        Text('Business management',
            style: Theme.of(context).textTheme.headlineMedium),
        const SizedBox(height: 6),
        const Text(
          'Manage the day-to-day restaurant operations from this Android device. '
          'Changes use your existing restaurant workspace and permissions.',
        ),
        const SizedBox(height: 18),
        for (final entry in entries)
          Card(
            margin: const EdgeInsets.only(bottom: 10),
            child: ListTile(
              contentPadding:
                  const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
              leading: CircleAvatar(
                backgroundColor: const Color(0xFFEDE5FA),
                foregroundColor: const Color(0xFF513B7A),
                child: Icon(entry.icon),
              ),
              title: Text(entry.title,
                  style: const TextStyle(fontWeight: FontWeight.w700)),
              subtitle: Text(entry.subtitle),
              trailing: const Icon(Icons.chevron_right),
              enabled: entry.enabled,
              onTap: entry.enabled ? entry.onTap : null,
            ),
          ),
        const SizedBox(height: 8),
        Card(
          color: const Color(0xFFF5F0FC),
          child: const Padding(
            padding: EdgeInsets.all(16),
            child: Text(
              'Additional Android workflows still being added: cash register '
              'opening/closing and expense entry, customer CRM and loyalty, '
              'reservations and waitlist, and multi-outlet administration. '
              'These are not presented as active until their Android data '
              'workflows and permissions are implemented.',
              style: TextStyle(color: Color(0xFF44365D)),
            ),
          ),
        ),
      ],
    );
  }
}

class _ManagementEntry {
  const _ManagementEntry({
    required this.title,
    required this.subtitle,
    required this.icon,
    required this.enabled,
    required this.onTap,
  });
  final String title;
  final String subtitle;
  final IconData icon;
  final bool enabled;
  final VoidCallback onTap;
}
