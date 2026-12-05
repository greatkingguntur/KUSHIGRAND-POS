// ignore: deprecated_member_use
import 'package:flutter/material.dart';


import '../data/app_database.dart';
import '../data/auth_repository.dart';
import '../data/menu_repository.dart';
import '../data/stock_repository.dart';
import 'purchase_management_page.dart';
import 'ingredient_recipe_page.dart';

class InventoryPage extends StatefulWidget {
  const InventoryPage({super.key, required this.actor});
  final AuthSession actor;

  @override
  State<InventoryPage> createState() => _InventoryPageState();
}

class _InventoryPageState extends State<InventoryPage> {
  final stock = StockRepository(AppDatabase.instance);
  final menu = MenuRepository(AppDatabase.instance);
  List<Map<String, Object?>> items = [];
  List<MenuItem> allItems = [];
  bool loading = true;
  bool lowOnly = false;
  String? error;

  @override
  void initState() { super.initState(); load(); }

  Future<void> load({bool showLoading = true}) async {
    // Preserve the filter widget tree while its switch callback is running.
    if (mounted && showLoading) {
      setState(() { loading = true; error = null; });
    } else if (mounted) {
      setState(() => error = null);
    }
    try {
      final results = await Future.wait([
        stock.getInventory(actor: widget.actor, lowStockOnly: lowOnly),
        menu.getMenuItems(actor: widget.actor),
      ]);
      if (mounted) {
        setState(() {
          items = results[0] as List<Map<String, Object?>>;
          allItems = results[1] as List<MenuItem>;
          loading = false;
        });
      }
    } catch (e) {
      if (mounted) setState(() { error = e.toString(); loading = false; });
    }
  }

  String qty(Object? value) => ((value as int? ?? 0) / 1000).toStringAsFixed(3).replaceFirst(RegExp(r'\.000$'), '');

  Future<void> enableItem(MenuItem item) async {
    final opening = TextEditingController(text: '0');
    final threshold = TextEditingController(text: '0');
    final saved = await showDialog<bool>(context: context, builder: (ctx) => AlertDialog(
      title: Text('Track stock — ${item.name}'),
      content: Column(mainAxisSize: MainAxisSize.min, children: [
        TextField(controller: opening, keyboardType: const TextInputType.numberWithOptions(decimal: true),
          decoration: const InputDecoration(labelText: 'Opening quantity')),
        TextField(controller: threshold, keyboardType: const TextInputType.numberWithOptions(decimal: true),
          decoration: const InputDecoration(labelText: 'Low-stock alert at')),
      ]),
      actions: [
        TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
        FilledButton(onPressed: () async {
          int parse(TextEditingController c) => ((double.tryParse(c.text.trim()) ?? -1) * 1000).round();
          final a = parse(opening), b = parse(threshold);
          if (a < 0 || b < 0) return;
          try {
            await stock.enableTracking(actor: widget.actor, menuItemId: item.id,
              openingQuantityMilli: a, lowStockThresholdMilli: b,
              idempotencyKey: 'inventory-enable-${item.id}');
            if (ctx.mounted) Navigator.pop(ctx, true);
          } catch (e) {
            if (ctx.mounted) ScaffoldMessenger.of(ctx).showSnackBar(SnackBar(content: Text(e.toString())));
          }
        }, child: const Text('Enable tracking')),
      ],
    ));
    opening.dispose(); threshold.dispose();
    if (saved == true) await load();
  }

  Future<void> adjust(Map<String, Object?> item) async {
    final quantity = TextEditingController();
    final reason = TextEditingController();
    final saved = await showDialog<bool>(context: context, builder: (ctx) => AlertDialog(
      title: Text('Adjust stock — ${item['name']}'),
      content: Column(mainAxisSize: MainAxisSize.min, children: [
        Text('Current stock: ${qty(item['stock_quantity_milli'])}'),
        TextField(controller: quantity, keyboardType: const TextInputType.numberWithOptions(decimal: true, signed: true),
          decoration: const InputDecoration(labelText: 'Quantity change (+/-)')),
        TextField(controller: reason, decoration: const InputDecoration(labelText: 'Reason')),
      ]),
      actions: [
        TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
        FilledButton(onPressed: () async {
          final parsed = double.tryParse(quantity.text.trim());
          if (parsed == null || parsed == 0 || reason.text.trim().isEmpty) return;
          try {
            await stock.adjustStock(actor: widget.actor, menuItemId: item['id']! as String,
              quantityDeltaMilli: (parsed * 1000).round(), reason: reason.text,
              idempotencyKey: 'manual-stock-${DateTime.now().microsecondsSinceEpoch}');
            if (ctx.mounted) Navigator.pop(ctx, true);
          } catch (e) {
            if (ctx.mounted) ScaffoldMessenger.of(ctx).showSnackBar(SnackBar(content: Text(e.toString())));
          }
        }, child: const Text('Save adjustment')),
      ],
    ));
    quantity.dispose(); reason.dispose();
    if (saved == true) await load();
  }

  @override
  Widget build(BuildContext context) {
    if (!widget.actor.can(PosPermission.manageInventory)) {
      return const Center(child: Padding(padding: EdgeInsets.all(24),
        child: Text('You do not have permission to manage inventory. Ask the owner for access.')));
    }
    final tracked = items.map((e) => e['id']).toSet();
    final untracked = allItems.where((e) => !tracked.contains(e.id)).toList();
    return RefreshIndicator(onRefresh: load, child: ListView(
      padding: const EdgeInsets.all(20),
      children: [
        Row(children: [
          Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text('Inventory', style: Theme.of(context).textTheme.headlineMedium),
            const Text('Stock is measured in units; 1.000 represents one menu item'),
          ])),
          IconButton(
            tooltip: 'Ingredients and recipes',
            onPressed: () async {
              await Navigator.of(context).push(MaterialPageRoute<void>(
                builder: (_) => IngredientRecipePage(actor: widget.actor),
              ));
              if (mounted) await load();
            },
            icon: const Icon(Icons.restaurant_menu),
          ),
          IconButton(
            tooltip: 'Suppliers and purchases',
            onPressed: () async {
              await Navigator.of(context).push(MaterialPageRoute<void>(
                builder: (_) => PurchaseManagementPage(actor: widget.actor),
              ));
              if (mounted) await load();
            },
            icon: const Icon(Icons.shopping_cart_outlined),
          ),
          IconButton(onPressed: load, icon: const Icon(Icons.refresh)),
        ]),
        SwitchListTile(
          contentPadding: EdgeInsets.zero, title: const Text('Show low-stock items only'),
          value: lowOnly, onChanged: (value) { setState(() => lowOnly = value); load(showLoading: false); },
        ),
        if (error != null) Text(error!, style: TextStyle(color: Theme.of(context).colorScheme.error)),
        if (loading) const Center(child: CircularProgressIndicator()),
        if (!loading) ...[
          Text('Tracked items', style: Theme.of(context).textTheme.titleLarge),
          if (items.isEmpty) const Padding(padding: EdgeInsets.all(16), child: Text('No tracked stock items match this view.')),
          ...items.map((item) {
            final current = item['stock_quantity_milli'] as int;
            final threshold = item['low_stock_threshold_milli'] as int;
            final low = current <= threshold;
            return Card(child: ListTile(
              title: Text(item['name']! as String),
              subtitle: Text('Available: ${qty(current)} • Alert at: ${qty(threshold)}'),
              leading: Icon(low ? Icons.warning_amber_rounded : Icons.inventory_2_outlined,
                color: low ? Theme.of(context).colorScheme.error : null),
              trailing: IconButton(tooltip: 'Adjust stock', onPressed: () => adjust(item),
                icon: const Icon(Icons.edit_outlined)),
            ));
          }),
          const SizedBox(height: 20),
          Text('Enable stock tracking', style: Theme.of(context).textTheme.titleLarge),
          ...untracked.map((item) => Card(child: ListTile(
            title: Text(item.name),
            subtitle: const Text('Not stock-tracked'),
            trailing: TextButton(onPressed: () => enableItem(item), child: const Text('Track')),
          ))),
        ],
      ],
    ));
  }
}
