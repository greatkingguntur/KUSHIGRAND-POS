// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import '../data/app_database.dart';
import '../data/menu_repository.dart';
import '../data/menu_customization_repository.dart';
import '../data/auth_repository.dart';
import '../data/menu_catalog_importer.dart';

class MenuPage extends StatefulWidget {
  const MenuPage({super.key, required this.actor});
  final AuthSession actor;
  @override
  State<MenuPage> createState() => _MenuPageState();
}

class _MenuPageState extends State<MenuPage> {
  final repo = MenuRepository(AppDatabase.instance);
  final customizationRepo = MenuCustomizationRepository(AppDatabase.instance);
  List<MenuCategory> categories = [];
  List<MenuItem> items = [];
  List<MenuItem> reviewItems = [];
  String? filter;
  bool loading = true;
  String? error;

  @override
  void initState() { super.initState(); load(); }

  Future<void> load() async {
    setState(() { loading = true; error = null; });
    try {
      final c = await repo.getCategories();
      final m = await repo.getMenuItems(categoryId: filter);
      final review = widget.actor.can(PosPermission.approveMenuItems) && widget.actor.can(PosPermission.managePricesAndTax)
          ? await repo.getItemsNeedingReview() : <MenuItem>[];
      if (!mounted) return;
      setState(() { categories = c; items = m; reviewItems = review; loading = false; });
    } catch (e) {
      if (!mounted) return;
      setState(() { error = e.toString(); loading = false; });
    }
  }

  int? parsePrice(String input) {
    final s = input.trim();
    if (!RegExp(r'^\d+(\.\d{1,2})?$').hasMatch(s)) return null;
    final p = s.split('.');
    final rupees = int.tryParse(p[0]);
    if (rupees == null) return null;
    return rupees * 100 + (p.length == 1 ? 0 : int.parse(p[1].padRight(2, '0')));
  }

  String money(int p) => '₹${p ~/ 100}.${(p % 100).toString().padLeft(2, '0')}';

  Future<void> editCategory([MenuCategory? category]) async {
    final name = TextEditingController(text: category?.name ?? '');
    final order = TextEditingController(text: (category?.sortOrder ?? 0).toString());
    final saved = await showDialog<bool>(context: context, builder: (ctx) => AlertDialog(
      title: Text(category == null ? 'Add category' : 'Edit category'),
      content: Column(mainAxisSize: MainAxisSize.min, children: [
        TextField(controller: name, decoration: const InputDecoration(labelText: 'Category name')),
        TextField(controller: order, keyboardType: TextInputType.number, decoration: const InputDecoration(labelText: 'Display order')),
      ]),
      actions: [
        TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
        FilledButton(onPressed: () async {
          final sort = int.tryParse(order.text.trim());
          if (name.text.trim().isEmpty || sort == null) return;
          try {
            await repo.saveCategory(actor: widget.actor, id: category?.id, name: name.text, sortOrder: sort, isActive: category?.isActive ?? true);
            if (ctx.mounted) Navigator.pop(ctx, true);
          } catch (e) {
            if (ctx.mounted) ScaffoldMessenger.of(ctx).showSnackBar(SnackBar(content: Text(e.toString())));
          }
        }, child: const Text('Save')),
      ],
    ));
    name.dispose(); order.dispose();
    if (saved == true) await load();
  }

  Future<void> editItem([MenuItem? item]) async {
    final canChangePrices = widget.actor.can(PosPermission.managePricesAndTax);
    final name = TextEditingController(text: item?.name ?? '');
    final desc = TextEditingController(text: item?.description ?? '');
    final sku = TextEditingController(text: item?.sku ?? '');
    final initialPrice = item == null ? '' : '${item.pricePaise ~/ 100}.${(item.pricePaise % 100).toString().padLeft(2, '0')}';
    final price = TextEditingController(text: initialPrice);
    final active = categories.where((c) => c.isActive).toList();
    String? categoryId = item?.categoryId;
    int tax = item?.taxRateBasisPoints ?? 500;
    bool veg = item?.isVegetarian ?? true;
    bool available = item?.isAvailable ?? true;
    String? validation;

    final saved = await showDialog<bool>(context: context, builder: (ctx) => StatefulBuilder(
      builder: (ctx, setDialog) => AlertDialog(
        title: Text(item == null ? 'Add menu item' : 'Edit menu item'),
        content: SizedBox(width: 420, child: SingleChildScrollView(child: Column(mainAxisSize: MainAxisSize.min, children: [
          TextField(controller: name, decoration: const InputDecoration(labelText: 'Item name')),
          TextField(controller: desc, decoration: const InputDecoration(labelText: 'Description'), maxLines: 2),
          TextField(controller: sku, textCapitalization: TextCapitalization.characters,
            decoration: const InputDecoration(labelText: 'SKU / shared item code',
              helperText: 'Optional, but required to map this item across POS devices. Use the same code on every device.')),
          TextField(controller: price, readOnly: !canChangePrices, keyboardType: const TextInputType.numberWithOptions(decimal: true), decoration: InputDecoration(labelText: 'Price (₹)', helperText: canChangePrices ? null : 'Only authorised staff can change prices')),
          DropdownButtonFormField<String?>(
            initialValue: categoryId, decoration: const InputDecoration(labelText: 'Category'),
            items: [
              const DropdownMenuItem<String?>(value: null, child: Text('Uncategorised')),
              ...active.map((c) => DropdownMenuItem<String?>(value: c.id, child: Text(c.name))),
            ],
            onChanged: (v) => setDialog(() => categoryId = v),
          ),
          DropdownButtonFormField<int>(
            initialValue: tax, decoration: const InputDecoration(labelText: 'GST rate'),
            items: [0, 500, 1200, 1800, 2800].map((v) => DropdownMenuItem(value: v, child: Text('${v / 100}%'))).toList(),
            onChanged: canChangePrices ? (v) { if (v != null) setDialog(() => tax = v); } : null,
          ),
          SwitchListTile(contentPadding: EdgeInsets.zero, title: const Text('Vegetarian'), value: veg, onChanged: (v) => setDialog(() => veg = v)),
          SwitchListTile(contentPadding: EdgeInsets.zero, title: const Text('Available'), value: available, onChanged: (v) => setDialog(() => available = v)),
          if (validation != null) Text(validation!, style: TextStyle(color: Theme.of(ctx).colorScheme.error)),
        ]))),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
          FilledButton(onPressed: () async {
            final paise = parsePrice(price.text);
            if (name.text.trim().isEmpty || paise == null) {
              setDialog(() => validation = 'Enter an item name and valid price with up to 2 decimals.');
              return;
            }
            try {
              await repo.saveMenuItem(actor: widget.actor, id: item?.id, categoryId: categoryId, name: name.text, description: desc.text, sku: sku.text, pricePaise: paise, taxRateBasisPoints: tax, isVegetarian: veg, isAvailable: available);
              if (ctx.mounted) Navigator.pop(ctx, true);
            } catch (e) { setDialog(() => validation = e.toString()); }
          }, child: const Text('Save item')),
        ],
      ),
    ));
    name.dispose(); desc.dispose(); sku.dispose(); price.dispose();
    if (saved == true) await load();
  }

  Future<void> reviewItem(MenuItem item) async {
    final price = TextEditingController(text: (item.pricePaise / 100).toStringAsFixed(2));
    int tax = item.taxRateBasisPoints;
    String? validation;
    final approved = await showDialog<bool>(context: context, builder: (ctx) => StatefulBuilder(
      builder: (ctx, setDialog) => AlertDialog(
        title: const Text('Review imported menu item'),
        content: SizedBox(width: 380, child: Column(mainAxisSize: MainAxisSize.min, children: [
          Align(alignment: Alignment.centerLeft, child: Text(item.name, style: Theme.of(ctx).textTheme.titleMedium)),
          const SizedBox(height: 8),
          Text('Source page: ${item.sourcePage ?? 'Unknown'}. Confirm the printed price and applicable GST before approval.'),
          TextField(controller: price, keyboardType: const TextInputType.numberWithOptions(decimal: true),
            decoration: const InputDecoration(labelText: 'Verified price (₹)')),
          DropdownButtonFormField<int>(
            initialValue: tax,
            decoration: const InputDecoration(labelText: 'Verified GST rate'),
            items: [0, 500, 1200, 1800, 2800].map((v) => DropdownMenuItem(value: v, child: Text('${v / 100}%'))).toList(),
            onChanged: (v) { if (v != null) setDialog(() => tax = v); },
          ),
          if (validation != null) Align(alignment: Alignment.centerLeft,
            child: Text(validation!, style: TextStyle(color: Theme.of(ctx).colorScheme.error))),
        ])),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
          FilledButton(onPressed: () async {
            final paise = parsePrice(price.text);
            if (paise == null) { setDialog(() => validation = 'Enter a valid price.'); return; }
            try {
              await repo.approveMenuItem(actor: widget.actor, id: item.id,
                pricePaise: paise, taxRateBasisPoints: tax);
              if (ctx.mounted) Navigator.pop(ctx, true);
            } catch (e) { setDialog(() => validation = e.toString()); }
          }, child: const Text('Approve item')),
        ],
      ),
    ));
    price.dispose();
    if (approved == true) await load();
  }

  Future<void> importPrintedMenu() async {
    final confirm = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Import Kushi Grand menu?'),
        content: Text('Import ${kushiGrandCatalog.length} clearly transcribed items. Existing imported items will be skipped. Imported entries require owner review before production use.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Import')),
        ],
      ),
    );
    if (confirm != true || !mounted) return;
    try {
      final inserted = await MenuCatalogImporter(AppDatabase.instance).importReadableItems(actor: widget.actor);
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Imported $inserted new items. Existing items were left unchanged.')),
      );
      await load();
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Menu import failed: $e')),
      );
    }
  }

  Future<void> configureModifiers(MenuItem item) async {
    final groupName = TextEditingController();
    final optionName = TextEditingController();
    final extraPrice = TextEditingController(text: '0');
    final minimum = TextEditingController(text: '0');
    final maximum = TextEditingController(text: '1');
    String type = 'addon';
    String? validation;
    final saved = await showDialog<bool>(context: context, builder: (ctx) =>
      StatefulBuilder(builder: (ctx, refresh) => AlertDialog(
        title: Text('Variants & add-ons • ${item.name}'),
        content: SizedBox(width: 420, child: SingleChildScrollView(child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Align(alignment: Alignment.centerLeft, child: Text('Create a modifier group')),
            TextField(controller: groupName, decoration: const InputDecoration(labelText: 'Group name (e.g. Size, Extra toppings)')),
            DropdownButtonFormField<String>(
              initialValue: type,
              decoration: const InputDecoration(labelText: 'Group type'),
              items: const [
                DropdownMenuItem(value: 'variant', child: Text('Variant / size')),
                DropdownMenuItem(value: 'addon', child: Text('Add-on / extra ingredient')),
              ],
              onChanged: (value) => refresh(() {
                if (value != null) {
                  type = value;
                  if (type == 'variant') { minimum.text = '1'; maximum.text = '1'; }
                  else { minimum.text = '0'; maximum.text = '1'; }
                }
              }),
            ),
            Row(children: [
              Expanded(child: TextField(controller: minimum, keyboardType: TextInputType.number, decoration: const InputDecoration(labelText: 'Minimum'))),
              const SizedBox(width: 12),
              Expanded(child: TextField(controller: maximum, keyboardType: TextInputType.number, decoration: const InputDecoration(labelText: 'Maximum'))),
            ]),
            const Divider(),
            const Align(alignment: Alignment.centerLeft, child: Text('First option')),
            TextField(controller: optionName, decoration: const InputDecoration(labelText: 'Option name (e.g. Large, Extra cheese)')),
            TextField(controller: extraPrice, keyboardType: const TextInputType.numberWithOptions(decimal: true), decoration: const InputDecoration(labelText: 'Extra price (₹)')),
            if (validation != null) Text(validation!, style: TextStyle(color: Theme.of(ctx).colorScheme.error)),
          ],
        ))),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
          FilledButton(onPressed: () async {
            final min = int.tryParse(minimum.text);
            final max = int.tryParse(maximum.text);
            final price = parsePrice(extraPrice.text);
            if (groupName.text.trim().isEmpty || optionName.text.trim().isEmpty ||
                min == null || max == null || price == null || min < 0 || max < min || max > 50 ||
                (type == 'variant' && max != 1)) {
              refresh(() => validation = 'Enter valid group, option, selection limits and price.');
              return;
            }
            try {
              final groupId = await customizationRepo.saveGroup(
                actor: widget.actor, name: groupName.text, type: type,
                selectionMin: min, selectionMax: max,
              );
              await customizationRepo.saveOption(
                actor: widget.actor, groupId: groupId,
                name: optionName.text, priceDeltaPaise: price,
              );
              await customizationRepo.assignGroup(
                actor: widget.actor, menuItemId: item.id, groupId: groupId, assigned: true,
              );
              if (ctx.mounted) Navigator.pop(ctx, true);
            } catch (e) {
              refresh(() => validation = e.toString());
            }
          }, child: const Text('Create & assign')),
        ],
      )));
    groupName.dispose(); optionName.dispose(); extraPrice.dispose(); minimum.dispose(); maximum.dispose();
    if (saved == true && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Modifier group created and assigned. Add further options from the group editor when available.')));
    }
  }

  Future<void> deleteItem(MenuItem item) async {
    final yes = await showDialog<bool>(context: context, builder: (ctx) => AlertDialog(
      title: const Text('Delete menu item?'),
      content: Text('Delete ${item.name}?'),
      actions: [
        TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
        FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Delete')),
      ],
    ));
    if (yes == true) { await repo.deleteMenuItem(widget.actor, item.id); await load(); }
  }

  @override
  Widget build(BuildContext context) {
    return Padding(padding: const EdgeInsets.all(16), child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Wrap(alignment: WrapAlignment.spaceBetween, spacing: 8, runSpacing: 8, children: [
        Text('Menu management', style: Theme.of(context).textTheme.headlineSmall),
        Wrap(spacing: 8, children: [
          if (widget.actor.can(PosPermission.manageMenu)) ...[
            OutlinedButton.icon(onPressed: importPrintedMenu, icon: const Icon(Icons.download_outlined), label: const Text('Import printed menu')),
            OutlinedButton.icon(onPressed: () => editCategory(), icon: const Icon(Icons.category_outlined), label: const Text('Add category')),
          ],
          if (widget.actor.can(PosPermission.manageMenu) && widget.actor.can(PosPermission.managePricesAndTax))
            FilledButton.icon(onPressed: () => editItem(), icon: const Icon(Icons.add), label: const Text('Add item')),
        ]),
      ]),
      const SizedBox(height: 12),
      if (categories.isNotEmpty) SizedBox(height: 44, child: ListView(scrollDirection: Axis.horizontal, children: [
        ChoiceChip(label: const Text('All'), selected: filter == null, onSelected: (_) { setState(() => filter = null); load(); }),
        ...categories.where((c) => c.isActive).map((c) => Padding(padding: const EdgeInsets.only(left: 6), child: ChoiceChip(label: Text(c.name), selected: filter == c.id, onSelected: (_) { setState(() => filter = c.id); load(); }))),
      ])),
      const SizedBox(height: 8),
      if (reviewItems.isNotEmpty) Card(
        child: ExpansionTile(
          initiallyExpanded: true,
          leading: const Icon(Icons.fact_check_outlined, color: Colors.deepOrange),
          title: Text('Owner review required (${reviewItems.length})'),
          subtitle: const Text('These imported items are excluded from billing until approved.'),
          children: reviewItems.map((item) => ListTile(
            title: Text(item.name),
            subtitle: Text('Page ${item.sourcePage ?? '—'} • Current transcribed price ${money(item.pricePaise)} • GST ${item.taxRateBasisPoints / 100}%'),
            trailing: FilledButton.tonal(onPressed: () => reviewItem(item), child: const Text('Review')),
          )).toList(),
        ),
      ),
      Expanded(child: loading ? const Center(child: CircularProgressIndicator()) : error != null ? Center(child: Text(error!)) : items.isEmpty
        ? const Center(child: Text('No menu items yet. Add your first item.'))
        : ListView.builder(itemCount: items.length, itemBuilder: (ctx, i) {
          final item = items[i];
          final matches = categories.where((c) => c.id == item.categoryId).toList();
          final categoryName = matches.isEmpty ? 'Uncategorised' : matches.first.name;
          return Card(child: ListTile(
            leading: Icon(Icons.circle, size: 14, color: item.isVegetarian ? Colors.green : Colors.red),
            title: Text(item.name),
            subtitle: Text('$categoryName • GST ${item.taxRateBasisPoints / 100}% • ${item.isAvailable ? 'Available' : 'Unavailable'}${item.sku == null ? '' : ' • SKU ${item.sku}'}${item.needsReview ? ' • REVIEW REQUIRED' : ''}'),
            trailing: Row(mainAxisSize: MainAxisSize.min, children: [
              if (item.needsReview) const Tooltip(message: 'Verify printed price and GST before use', child: Icon(Icons.warning_amber_rounded, color: Colors.deepOrange)),
              Text(money(item.pricePaise)),
              if (widget.actor.can(PosPermission.manageMenu)) ...[
                IconButton(tooltip: 'Configure variants and add-ons', onPressed: () => configureModifiers(item), icon: const Icon(Icons.tune)),
                IconButton(onPressed: () => editItem(item), icon: const Icon(Icons.edit_outlined)),
              ],
              if (widget.actor.can(PosPermission.deleteMenuItems))
                IconButton(onPressed: () => deleteItem(item), icon: const Icon(Icons.delete_outline)),
            ]),
          ));
        })),
      if (categories.any((c) => !c.isActive)) ExpansionTile(title: const Text('Inactive categories'), children: categories.where((c) => !c.isActive).map((c) => ListTile(
        title: Text(c.name),
        trailing: widget.actor.can(PosPermission.manageMenu)
          ? TextButton(onPressed: () async { await repo.setCategoryActive(widget.actor, c.id, true); await load(); }, child: const Text('Reactivate'))
          : const SizedBox.shrink(),
      )).toList()),
    ]));
  }
}
