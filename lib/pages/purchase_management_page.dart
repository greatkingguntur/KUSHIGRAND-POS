// ignore: deprecated_member_use
import 'package:flutter/material.dart';

import '../widgets/pos_responsive.dart';

import '../data/app_database.dart';
import '../data/auth_repository.dart';
import '../data/menu_repository.dart';
import '../data/purchase_repository.dart';
import '../data/stock_repository.dart';

class PurchaseManagementPage extends StatefulWidget {
  const PurchaseManagementPage({super.key, required this.actor});
  final AuthSession actor;

  @override
  State<PurchaseManagementPage> createState() => _PurchaseManagementPageState();
}

class _PurchaseManagementPageState extends State<PurchaseManagementPage> {
  final purchases = PurchaseRepository(AppDatabase.instance);
  final menu = MenuRepository(AppDatabase.instance);
  final stock = StockRepository(AppDatabase.instance);
  List<Map<String, Object?>> suppliers = [];
  List<Map<String, Object?>> history = [];
  List<MenuItem> menuItems = [];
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
      final result = await Future.wait([
        purchases.getSuppliers(actor: widget.actor),
        purchases.getPurchases(actor: widget.actor),
        menu.getMenuItems(actor: widget.actor),
        stock.getInventory(actor: widget.actor),
      ]);
      if (!mounted) return;
      final trackedIds = (result[3] as List<Map<String, Object?>>)
          .map((item) => item['id'] as String).toSet();
      setState(() {
        suppliers = result[0] as List<Map<String, Object?>>;
        history = result[1] as List<Map<String, Object?>>;
        menuItems = (result[2] as List<MenuItem>)
            .where((item) => trackedIds.contains(item.id) && item.sku != null && item.sku!.isNotEmpty)
            .toList();
        loading = false;
      });
    } catch (e) {
      if (mounted) setState(() { error = e.toString(); loading = false; });
    }
  }

  String money(Object? raw) {
    final paise = raw as int? ?? 0;
    return '₹${paise ~/ 100}.${(paise % 100).toString().padLeft(2, '0')}';
  }

  String quantity(Object? raw) {
    final milli = raw as int? ?? 0;
    return (milli / 1000).toStringAsFixed(3).replaceFirst(RegExp(r'\.000$'), '');
  }

  int? parseRupees(String raw) {
    final value = raw.trim();
    if (!RegExp(r'^\d+(\.\d{1,2})?$').hasMatch(value)) return null;
    final parts = value.split('.');
    final rupees = int.tryParse(parts[0]);
    if (rupees == null) return null;
    return rupees * 100 + (parts.length == 1 ? 0 : int.parse(parts[1].padRight(2, '0')));
  }

  Future<void> addSupplier() async {
    final name = TextEditingController();
    final phone = TextEditingController();
    final gstin = TextEditingController();
    final email = TextEditingController();
    final address = TextEditingController();
    final saved = await showDialog<bool>(context: context, builder: (ctx) => AlertDialog(
      title: const Text('Add supplier'),
      content: SizedBox(width: PosResponsive.dialogWidth(context, maxWidth: 440), child: SingleChildScrollView(child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          TextField(controller: name, textCapitalization: TextCapitalization.words,
            decoration: const InputDecoration(labelText: 'Supplier name *')),
          TextField(controller: phone, keyboardType: TextInputType.phone,
            decoration: const InputDecoration(labelText: 'Phone')),
          TextField(controller: email, keyboardType: TextInputType.emailAddress,
            decoration: const InputDecoration(labelText: 'Email')),
          TextField(controller: gstin, textCapitalization: TextCapitalization.characters,
            decoration: const InputDecoration(labelText: 'GSTIN')),
          TextField(controller: address, maxLines: 2,
            decoration: const InputDecoration(labelText: 'Address')),
        ],
      ))),
      actions: [
        TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
        FilledButton(onPressed: () async {
          try {
            await purchases.saveSupplier(actor: widget.actor, name: name.text,
              phone: phone.text, email: email.text, gstin: gstin.text, address: address.text);
            if (ctx.mounted) Navigator.pop(ctx, true);
          } catch (e) {
            if (ctx.mounted) ScaffoldMessenger.of(ctx).showSnackBar(SnackBar(content: Text(e.toString())));
          }
        }, child: const Text('Save supplier')),
      ],
    ));
    name.dispose(); phone.dispose(); gstin.dispose(); email.dispose(); address.dispose();
    if (saved == true) await load();
  }

  Future<void> receivePurchase() async {
    if (suppliers.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Add a supplier before recording a purchase.')));
      return;
    }
    if (menuItems.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Enable stock tracking and assign a SKU to a menu item first.')));
      return;
    }
    String supplierId = suppliers.first['id'] as String;
    String itemId = menuItems.first.id;
    final invoice = TextEditingController();
    final qty = TextEditingController(text: '1');
    final unitCost = TextEditingController(text: '0.00');
    final saved = await showDialog<bool>(context: context, builder: (ctx) => StatefulBuilder(
      builder: (ctx, refreshDialog) => AlertDialog(
        title: const Text('Receive supplier purchase'),
        content: SizedBox(width: PosResponsive.dialogWidth(context, maxWidth: 440), child: SingleChildScrollView(child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            DropdownButtonFormField<String>(
              initialValue: supplierId, isExpanded: true,
              decoration: const InputDecoration(labelText: 'Supplier'),
              items: suppliers.map((s) => DropdownMenuItem<String>(
                value: s['id'] as String, child: Text(s['name'] as String))).toList(),
              onChanged: (v) { if (v != null) refreshDialog(() => supplierId = v); },
            ),
            TextField(controller: invoice, decoration: const InputDecoration(labelText: 'Invoice number *')),
            DropdownButtonFormField<String>(
              initialValue: itemId, isExpanded: true,
              decoration: const InputDecoration(labelText: 'Stock item'),
              items: menuItems.map((item) => DropdownMenuItem<String>(
                value: item.id, child: Text('${item.name} • ${item.sku}'))).toList(),
              onChanged: (v) { if (v != null) refreshDialog(() => itemId = v); },
            ),
            TextField(controller: qty, keyboardType: const TextInputType.numberWithOptions(decimal: true),
              decoration: const InputDecoration(labelText: 'Quantity received')),
            TextField(controller: unitCost, keyboardType: const TextInputType.numberWithOptions(decimal: true),
              decoration: const InputDecoration(labelText: 'Unit cost (₹)')),
          ],
        ))),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
          FilledButton(onPressed: () async {
            final quantity = double.tryParse(qty.text.trim());
            final cost = parseRupees(unitCost.text);
            if (invoice.text.trim().isEmpty || quantity == null || quantity <= 0 ||
                quantity > 1000000000 || cost == null) {
              ScaffoldMessenger.of(ctx).showSnackBar(
                const SnackBar(content: Text('Enter an invoice number, positive quantity and valid unit cost.')));
              return;
            }
            try {
              final milli = (quantity * 1000).round();
              if (milli <= 0) throw ArgumentError('Quantity is too small.');
              await purchases.receivePurchase(actor: widget.actor,
                supplierId: supplierId, invoiceNumber: invoice.text,
                lines: [PurchaseLineInput(menuItemId: itemId,
                  quantityMilli: milli, unitCostPaise: cost)],
                idempotencyKey: 'purchase-${DateTime.now().microsecondsSinceEpoch}');
              if (ctx.mounted) Navigator.pop(ctx, true);
            } catch (e) {
              if (ctx.mounted) ScaffoldMessenger.of(ctx).showSnackBar(SnackBar(content: Text(e.toString())));
            }
          }, child: const Text('Receive stock')),
        ],
      ),
    ));
    invoice.dispose(); qty.dispose(); unitCost.dispose();
    if (saved == true) await load();
  }

  @override
  Widget build(BuildContext context) {
    if (!widget.actor.can(PosPermission.manageInventory)) {
      return const Center(child: Text('You do not have permission to manage purchases.'));
    }
    return RefreshIndicator(onRefresh: load, child: ListView(
      padding: const EdgeInsets.all(20),
      children: [
        Row(children: [
          Expanded(child: Text('Suppliers & purchases',
            style: Theme.of(context).textTheme.headlineMedium)),
          IconButton(onPressed: load, tooltip: 'Refresh', icon: const Icon(Icons.refresh)),
        ]),
        const SizedBox(height: 8),
        const Text('Record supplier invoices and receive stock into tracked menu inventory.'),
        const SizedBox(height: 12),
        Wrap(spacing: 8, runSpacing: 8, children: [
          FilledButton.icon(onPressed: addSupplier,
            icon: const Icon(Icons.person_add_alt_1), label: const Text('Add supplier')),
          FilledButton.icon(onPressed: receivePurchase,
            icon: const Icon(Icons.add_shopping_cart), label: const Text('Receive purchase')),
        ]),
        if (error != null) Padding(padding: const EdgeInsets.only(top: 12),
          child: Text(error!, style: TextStyle(color: Theme.of(context).colorScheme.error))),
        const SizedBox(height: 20),
        Text('Suppliers (${suppliers.length})', style: Theme.of(context).textTheme.titleLarge),
        if (loading) const Center(child: CircularProgressIndicator()),
        if (!loading && suppliers.isEmpty) const Card(
          child: ListTile(
            leading: Icon(Icons.info_outline),
            title: Text('No suppliers yet'),
            subtitle: Text('Add your first supplier to record invoices and receive stock.'),
          ),
        ),
        ...suppliers.map((supplier) => Card(child: ListTile(
          leading: const Icon(Icons.store_outlined),
          title: Text(supplier['name'] as String),
          subtitle: Text((supplier['phone'] as String?) ?? (supplier['gstin'] as String?) ?? 'Supplier'),
        ))),
        const SizedBox(height: 20),
        Text('Received purchases (${history.length})',
          style: Theme.of(context).textTheme.titleLarge),
        if (!loading && history.isEmpty) const Card(
          child: ListTile(
            leading: Icon(Icons.receipt_long),
            title: Text('No purchase invoices yet'),
            subtitle: Text('Received supplier invoices will appear here.'),
          ),
        ),
        ...history.map((purchase) {
          final date = DateTime.fromMillisecondsSinceEpoch(
            purchase['received_at_utc_ms'] as int).toLocal();
          return Card(child: ListTile(
            leading: const Icon(Icons.inventory_2_outlined),
            title: Text('${purchase['supplier_name']} • ${purchase['invoice_number']}'),
            subtitle: Text('${purchase['line_count']} line(s) • ${date.toString().substring(0, 16)}'),
            trailing: Text(money(purchase['total_cost_paise']),
              style: const TextStyle(fontWeight: FontWeight.w700)),
            onTap: () async {
              final lines = await purchases.getPurchaseItems(purchase['id'] as String, actor: widget.actor);
              if (!context.mounted) return;
              await showDialog<void>(context: context, builder: (ctx) => AlertDialog(
                title: Text('Invoice ${purchase['invoice_number']}'),
                content: SizedBox(width: PosResponsive.dialogWidth(context, maxWidth: 420), child: ListView(shrinkWrap: true,
                  children: lines.map((line) => ListTile(
                    title: Text(line['item_name_snapshot'] as String),
                    subtitle: Text('${quantity(line['quantity_milli'])} × ${money(line['unit_cost_paise'])}'),
                    trailing: Text(money(line['line_total_paise'])),
                  )).toList())),
                actions: [TextButton(onPressed: () => Navigator.pop(ctx),
                  child: const Text('Close'))],
              ));
            },
          ));
        }),
      ],
    ));
  }
}
