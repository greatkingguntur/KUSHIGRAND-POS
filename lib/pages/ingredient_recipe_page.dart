// ignore: deprecated_member_use
import 'package:flutter/material.dart';


import '../data/app_database.dart';
import '../data/auth_repository.dart';
import '../data/ingredient_repository.dart';
import '../data/menu_repository.dart';

class IngredientRecipePage extends StatefulWidget {
  const IngredientRecipePage({super.key, required this.actor});
  final AuthSession actor;

  @override
  State<IngredientRecipePage> createState() => _IngredientRecipePageState();
}

class _IngredientRecipePageState extends State<IngredientRecipePage> {
  final repository = IngredientRepository(AppDatabase.instance);
  final menuRepository = MenuRepository(AppDatabase.instance);
  List<MenuItem> menuItems = [];
  List<Map<String, Object?>> ingredients = [];
  List<Map<String, Object?>> recipe = [];
  String? selectedMenuItemId;
  bool loading = true;
  bool saving = false;
  String? error;

  @override
  void initState() {
    super.initState();
    load();
  }

  Future<void> load() async {
    setState(() { loading = true; error = null; });
    try {
      final results = await Future.wait([
        menuRepository.getMenuItems(actor: widget.actor),
        repository.getIngredients(actor: widget.actor),
      ]);
      if (!mounted) return;
      menuItems = results[0] as List<MenuItem>;
      ingredients = results[1] as List<Map<String, Object?>>;
      selectedMenuItemId ??= menuItems.isEmpty ? null : menuItems.first.id;
      await loadRecipe();
      if (mounted) setState(() => loading = false);
    } catch (e) {
      if (mounted) setState(() { error = e.toString(); loading = false; });
    }
  }

  Future<void> loadRecipe() async {
    final id = selectedMenuItemId;
    recipe = id == null ? [] : await repository.getRecipe(id, actor: widget.actor);
  }

  String formatQty(Object? value) =>
      ((value as int? ?? 0) / 1000).toStringAsFixed(3).replaceFirst(RegExp(r'\.000$'), '');

  Future<void> addIngredient() async {
    final name = TextEditingController();
    final opening = TextEditingController(text: '0');
    final threshold = TextEditingController(text: '0');
    var unit = 'g';
    final saved = await showDialog<bool>(context: context, builder: (ctx) => StatefulBuilder(
      builder: (ctx, refresh) => AlertDialog(
        title: const Text('Add ingredient'),
        content: SingleChildScrollView(child: Column(mainAxisSize: MainAxisSize.min, children: [
          TextField(controller: name, decoration: const InputDecoration(labelText: 'Ingredient name')),
          DropdownButtonFormField<String>(
            initialValue: unit,
            decoration: const InputDecoration(labelText: 'Unit'),
            items: const [
              DropdownMenuItem(value: 'g', child: Text('Grams (g)')),
              DropdownMenuItem(value: 'ml', child: Text('Millilitres (ml)')),
              DropdownMenuItem(value: 'each', child: Text('Each')),
            ],
            onChanged: (value) { if (value != null) refresh(() => unit = value); },
          ),
          TextField(controller: opening, keyboardType: const TextInputType.numberWithOptions(decimal: true),
            decoration: const InputDecoration(labelText: 'Opening stock')),
          TextField(controller: threshold, keyboardType: const TextInputType.numberWithOptions(decimal: true),
            decoration: const InputDecoration(labelText: 'Low-stock alert')),
        ])),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
          FilledButton(onPressed: () async {
            int parse(TextEditingController c) {
              final n = double.tryParse(c.text.trim());
              if (n == null || n < 0 || n > 1000000000) throw ArgumentError('Enter a valid quantity.');
              return (n * 1000).round();
            }
            try {
              await repository.saveIngredient(actor: widget.actor, name: name.text,
                unitCode: unit, openingStockMilli: parse(opening),
                lowStockThresholdMilli: parse(threshold));
              if (ctx.mounted) Navigator.pop(ctx, true);
            } catch (e) {
              if (ctx.mounted) ScaffoldMessenger.of(ctx).showSnackBar(SnackBar(content: Text(e.toString())));
            }
          }, child: const Text('Save ingredient')),
        ],
      ),
    ));
    name.dispose(); opening.dispose(); threshold.dispose();
    if (saved == true) await load();
  }

  Future<void> adjustIngredient(Map<String, Object?> ingredient) async {
    final quantity = TextEditingController();
    final reason = TextEditingController();
    final saved = await showDialog<bool>(context: context, builder: (ctx) => AlertDialog(
      title: Text('Adjust stock — ${ingredient['name']}'),
      content: Column(mainAxisSize: MainAxisSize.min, children: [
        Text('Current stock: ${formatQty(ingredient['stock_quantity_milli'])} ${ingredient['unit_code']}'),
        TextField(controller: quantity,
          keyboardType: const TextInputType.numberWithOptions(decimal: true, signed: true),
          decoration: const InputDecoration(labelText: 'Quantity change (+ restock / - waste)')),
        TextField(controller: reason, decoration: const InputDecoration(labelText: 'Reason')),
      ]),
      actions: [
        TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
        FilledButton(onPressed: () async {
          final value = double.tryParse(quantity.text.trim());
          if (value == null || value == 0 || value.abs() > 1000000000 || reason.text.trim().isEmpty) {
            ScaffoldMessenger.of(ctx).showSnackBar(const SnackBar(content: Text('Enter a valid non-zero quantity and reason.')));
            return;
          }
          try {
            await repository.adjustIngredientStock(actor: widget.actor,
              ingredientId: ingredient['id']! as String,
              quantityDeltaMilli: (value * 1000).round(),
              reason: reason.text,
              idempotencyKey: 'ingredient-adjust-${DateTime.now().microsecondsSinceEpoch}');
            if (ctx.mounted) Navigator.pop(ctx, true);
          } catch (e) {
            if (ctx.mounted) ScaffoldMessenger.of(ctx).showSnackBar(SnackBar(content: Text(e.toString())));
          }
        }, child: const Text('Save adjustment')),
      ],
    ));
    quantity.dispose();
    reason.dispose();
    if (saved == true) await load();
  }

  Future<void> addRecipeLine() async {
    if (selectedMenuItemId == null || ingredients.isEmpty) return;
    final used = recipe.map((e) => e['ingredient_id']).toSet();
    final available = ingredients.where((e) => !used.contains(e['id'])).toList();
    if (available.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('All active ingredients are already in this recipe.')));
      return;
    }
    String? ingredientId = available.first['id'] as String;
    final quantity = TextEditingController();
    final savedQuantity = await showDialog<double>(context: context, builder: (ctx) => StatefulBuilder(
      builder: (ctx, refresh) => AlertDialog(
        title: const Text('Add recipe ingredient'),
        content: Column(mainAxisSize: MainAxisSize.min, children: [
          DropdownButtonFormField<String>(
            initialValue: ingredientId,
            decoration: const InputDecoration(labelText: 'Ingredient'),
            items: available.map((item) => DropdownMenuItem(
              value: item['id']! as String,
              child: Text('${item['name']} (${item['unit_code']})'),
            )).toList(),
            onChanged: (value) => refresh(() => ingredientId = value),
          ),
          TextField(controller: quantity,
            keyboardType: const TextInputType.numberWithOptions(decimal: true),
            decoration: const InputDecoration(labelText: 'Quantity per 1 menu item')),
        ]),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
          FilledButton(onPressed: () {
            final value = double.tryParse(quantity.text.trim());
            if (value == null || value <= 0 || value > 1000000 || ingredientId == null) {
              ScaffoldMessenger.of(ctx).showSnackBar(const SnackBar(content: Text('Enter a valid positive quantity.')));
              return;
            }
            Navigator.pop(ctx, value);
          }, child: const Text('Add')),
        ],
      ),
    ));
    if (savedQuantity != null && ingredientId != null) {
      final value = savedQuantity;
      setState(() => recipe = [...recipe, {
        'ingredient_id': ingredientId,
        'quantity_per_menu_unit_milli': (value * 1000).round(),
        'name': available.firstWhere((e) => e['id'] == ingredientId)['name'],
        'unit_code': available.firstWhere((e) => e['id'] == ingredientId)['unit_code'],
      }]);
    }
    quantity.dispose();
  }

  Future<void> saveRecipe() async {
    final id = selectedMenuItemId;
    if (id == null || recipe.isEmpty) return;
    setState(() => saving = true);
    try {
      await repository.saveRecipe(actor: widget.actor, menuItemId: id,
        components: recipe.map((item) => RecipeComponentInput(
          ingredientId: item['ingredient_id']! as String,
          quantityPerMenuUnitMilli: item['quantity_per_menu_unit_milli']! as int,
        )).toList());
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Recipe saved. Ingredient stock will be deducted on each sale.')));
      await loadRecipe();
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(e.toString())));
    } finally {
      if (mounted) setState(() => saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    if (!widget.actor.can(PosPermission.manageInventory)) {
      return const Scaffold(body: Center(child: Text('You do not have permission to manage ingredient inventory.')));
    }
    return Scaffold(
      appBar: AppBar(title: const Text('Ingredients and recipes')),
      body: loading ? const Center(child: CircularProgressIndicator()) :
        RefreshIndicator(onRefresh: load, child: ListView(padding: const EdgeInsets.all(16), children: [
          if (error != null) Text(error!, style: TextStyle(color: Theme.of(context).colorScheme.error)),
          Row(children: [
            Expanded(child: Text('Ingredients', style: Theme.of(context).textTheme.titleLarge)),
            OutlinedButton.icon(onPressed: addIngredient, icon: const Icon(Icons.add), label: const Text('Ingredient')),
          ]),
          if (ingredients.isEmpty) const Text('Add ingredients before creating recipes.'),
          ...ingredients.map((item) => Card(
            margin: const EdgeInsets.only(top: 6),
            child: ListTile(
            contentPadding: const EdgeInsets.symmetric(horizontal: 12),
            title: Text(item['name']! as String),
            subtitle: Text('Stock: ${formatQty(item['stock_quantity_milli'])} ${item['unit_code']} • Low alert: ${formatQty(item['low_stock_threshold_milli'])}'),
            trailing: Row(mainAxisSize: MainAxisSize.min, children: [
              if ((item['stock_quantity_milli'] as int) <= (item['low_stock_threshold_milli'] as int))
                const Icon(Icons.warning_amber_rounded, color: Colors.orange),
              IconButton(tooltip: 'Restock or adjust', icon: const Icon(Icons.edit_outlined),
                onPressed: () => adjustIngredient(item)),
            ]),
          ))),
          const Divider(height: 32),
          Text('Menu item recipe', style: Theme.of(context).textTheme.titleLarge),
          if (menuItems.isEmpty) const Text('Create menu items before assigning recipes.'),
          if (menuItems.isNotEmpty) DropdownButtonFormField<String>(
            initialValue: selectedMenuItemId,
            decoration: const InputDecoration(labelText: 'Menu item'),
            items: menuItems.map((item) => DropdownMenuItem(value: item.id, child: Text(item.name))).toList(),
            onChanged: (value) async {
              setState(() => selectedMenuItemId = value);
              await loadRecipe();
              if (mounted) setState(() {});
            },
          ),
          const SizedBox(height: 12),
          ...recipe.map((item) => Card(child: ListTile(
            title: Text(item['name']! as String),
            subtitle: Text('${formatQty(item['quantity_per_menu_unit_milli'])} ${item['unit_code']} per menu item'),
            trailing: IconButton(icon: const Icon(Icons.delete_outline), tooltip: 'Remove from recipe',
              onPressed: () => setState(() => recipe = recipe.where((e) => e['ingredient_id'] != item['ingredient_id']).toList())),
          ))),
          if (menuItems.isNotEmpty && ingredients.isNotEmpty)
            OutlinedButton.icon(onPressed: addRecipeLine, icon: const Icon(Icons.add), label: const Text('Add recipe ingredient')),
          if (menuItems.isNotEmpty)
            FilledButton(onPressed: saving || recipe.isEmpty ? null : saveRecipe,
              child: saving ? const CircularProgressIndicator() : const Text('Save recipe')),
          const SizedBox(height: 12),
          const Text('Recipe quantities are consumed atomically when an order is placed. If an order is cancelled before payment, the ingredient quantities are restored.'),
        ])),
    );
  }
}
