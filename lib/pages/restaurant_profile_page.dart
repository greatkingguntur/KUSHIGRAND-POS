import 'dart:convert';

// Flutter 3.50 deprecates the umbrella import; Material UI migration is tracked separately.
// ignore: deprecated_member_use
import 'package:flutter/material.dart';

import '../data/app_database.dart';
import '../data/auth_repository.dart';
import '../data/restaurant_profile_repository.dart';

class RestaurantProfilePage extends StatefulWidget {
  const RestaurantProfilePage({super.key, required this.actor});
  final AuthSession actor;

  @override
  State<RestaurantProfilePage> createState() => _RestaurantProfilePageState();
}

class _RestaurantProfilePageState extends State<RestaurantProfilePage> {
  final repository = RestaurantProfileRepository(AppDatabase.instance);
  final nameController = TextEditingController();
  final gstinController = TextEditingController();
  String businessType = 'full_service';
  String taxMode = 'exclusive';
  String gstTreatment = 'not_registered';
  String gstSupplyType = 'intra_state';
  Set<String> orderTypes = {'dine_in', 'pickup', 'delivery'};
  Set<String> modules = {'billing', 'menu', 'orders', 'kitchen', 'tables', 'inventory', 'reports'};
  bool loading = true;
  bool saving = false;
  String? error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final profile = await repository.getProfile(actor: widget.actor);
      if (!mounted) return;
      setState(() {
        nameController.text = profile['restaurant_name'] as String? ?? '';
        gstinController.text = profile['gstin'] as String? ?? '';
        businessType = profile['business_type'] as String? ?? 'full_service';
        taxMode = profile['tax_mode'] as String? ?? 'exclusive';
        gstTreatment = profile['gst_treatment'] as String? ?? 'not_registered';
        gstSupplyType = profile['gst_supply_type'] as String? ?? 'intra_state';
        orderTypes = (jsonDecode(profile['enabled_order_types_json'] as String) as List).cast<String>().toSet();
        modules = (jsonDecode(profile['enabled_modules_json'] as String) as List).cast<String>().toSet();
        loading = false;
      });
    } catch (e) {
      if (mounted) setState(() { error = e.toString(); loading = false; });
    }
  }

  Future<void> _save() async {
    setState(() { saving = true; error = null; });
    try {
      await repository.saveProfile(
        actor: widget.actor,
        restaurantName: nameController.text,
        businessType: businessType,
        taxMode: taxMode,
        gstin: gstinController.text,
        gstTreatment: gstTreatment,
        gstSupplyType: gstSupplyType,
        enabledOrderTypes: orderTypes,
        enabledModules: modules,
      );
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Restaurant profile saved.')));
      setState(() => saving = false);
    } catch (e) {
      if (mounted) setState(() { error = e.toString(); saving = false; });
    }
  }

  @override
  void dispose() {
    nameController.dispose();
    gstinController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (!widget.actor.can(PosPermission.managePricesAndTax)) {
      return const Scaffold(body: Center(child: Text('You do not have permission to manage GST settings.')));
    }
    if (loading) return const Scaffold(body: Center(child: CircularProgressIndicator()));
    return Scaffold(
      appBar: AppBar(title: const Text('Restaurant profile')),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          Text('Restaurant identity', style: Theme.of(context).textTheme.titleLarge),
          const SizedBox(height: 8),
          TextField(controller: nameController, textCapitalization: TextCapitalization.words,
            decoration: const InputDecoration(labelText: 'Restaurant name', border: OutlineInputBorder())),
          const SizedBox(height: 12),
          DropdownButtonFormField<String>(
            initialValue: businessType,
            decoration: const InputDecoration(labelText: 'Restaurant type', border: OutlineInputBorder()),
            items: RestaurantProfileRepository.businessTypes.entries.map((e) =>
              DropdownMenuItem(value: e.key, child: Text(e.value))).toList(),
            onChanged: (value) { if (value != null) setState(() => businessType = value); },
          ),
          const SizedBox(height: 12),
          DropdownButtonFormField<String>(
            initialValue: taxMode,
            decoration: const InputDecoration(labelText: 'Menu price tax display', border: OutlineInputBorder()),
            items: const [
              DropdownMenuItem(value: 'exclusive', child: Text('Prices exclude tax')),
              DropdownMenuItem(value: 'inclusive', child: Text('Prices include tax')),
            ],
            onChanged: (value) { if (value != null) setState(() => taxMode = value); },
          ),
          const SizedBox(height: 12),
          TextField(controller: gstinController, textCapitalization: TextCapitalization.characters,
            decoration: const InputDecoration(labelText: 'GSTIN (required for taxable GST registration)', border: OutlineInputBorder())),
          const SizedBox(height: 20),
          Text('Central GST configuration', style: Theme.of(context).textTheme.titleLarge),
          const SizedBox(height: 6),
          const Text('GST is configured once here and applied to bills automatically. Select only the treatment applicable to your restaurant registration and premises.'),
          const SizedBox(height: 12),
          DropdownButtonFormField<String>(
            initialValue: gstTreatment,
            decoration: const InputDecoration(labelText: 'GST treatment', border: OutlineInputBorder()),
            items: RestaurantProfileRepository.gstTreatments.entries.map((entry) =>
              DropdownMenuItem(value: entry.key, child: Text(entry.value))).toList(),
            onChanged: (value) { if (value != null) setState(() => gstTreatment = value); },
          ),
          const SizedBox(height: 12),
          DropdownButtonFormField<String>(
            initialValue: gstSupplyType,
            decoration: const InputDecoration(labelText: 'Place of supply', border: OutlineInputBorder()),
            items: const [
              DropdownMenuItem(value: 'intra_state', child: Text('Intra-state – CGST + SGST')),
              DropdownMenuItem(value: 'inter_state', child: Text('Inter-state – IGST')),
            ],
            onChanged: (value) { if (value != null) setState(() => gstSupplyType = value); },
          ),
          if (gstTreatment == 'restaurant_5')
            const Padding(padding: EdgeInsets.only(top: 8), child: Text('5% GST: CGST 2.5% + SGST 2.5% for intra-state supply, or IGST 5% where applicable.')),
          if (gstTreatment == 'specified_premises_18')
            const Padding(padding: EdgeInsets.only(top: 8), child: Text('18% GST: CGST 9% + SGST 9% for intra-state supply, or IGST 18% where applicable.')),
          const SizedBox(height: 24),
          Text('Order types', style: Theme.of(context).textTheme.titleLarge),
          const Text('Choose the order workflows this restaurant uses.'),
          for (final entry in RestaurantProfileRepository.orderTypes.entries)
            CheckboxListTile(
              contentPadding: EdgeInsets.zero,
              title: Text(entry.value),
              value: orderTypes.contains(entry.key),
              onChanged: (checked) => setState(() {
                if (checked == true) { orderTypes.add(entry.key); } else { orderTypes.remove(entry.key); }
              }),
            ),
          const SizedBox(height: 16),
          Text('Enabled modules', style: Theme.of(context).textTheme.titleLarge),
          const Text('Billing and order management are always required. Other modules can be switched on as needed.'),
          for (final entry in RestaurantProfileRepository.modules.entries)
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: Text(entry.value),
              value: modules.contains(entry.key),
              onChanged: ['billing', 'orders'].contains(entry.key) ? null : (enabled) => setState(() {
                if (enabled) { modules.add(entry.key); } else { modules.remove(entry.key); }
              }),
            ),
          if (error != null) Padding(
            padding: const EdgeInsets.symmetric(vertical: 12),
            child: Text(error!, style: TextStyle(color: Theme.of(context).colorScheme.error)),
          ),
          const SizedBox(height: 12),
          SizedBox(height: 50, child: FilledButton.icon(
            onPressed: saving ? null : _save,
            icon: saving ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))
              : const Icon(Icons.save_outlined),
            label: Text(saving ? 'Saving…' : 'Save restaurant settings'),
          )),
        ],
      ),
    );
  }
}
