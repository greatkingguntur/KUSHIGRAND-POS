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
    final value = input.trim();
    if (!RegExp(r'^\d+(\.\d{1,2})?$').hasMatch(value)) {
      return null;
    }
    final parts = value.split('.');
    final rupees = int.tryParse(parts[0]);
    if (rupees == null || rupees < 0) return null;
    final paise = parts.length == 1
        ? 0
        : int.parse(parts[1].padRight(2, '0'));
    return rupees * 100 + paise;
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

  Future<void> reviewAllItems() async {
    final result = await showDialog<List<Map<String, Object?>>>(
      context: context,
      builder: (_) => _BulkMenuReviewDialog(items: reviewItems),
    );
    if (result == null || !mounted) return;
    try {
      for (final entry in result) {
        await repo.approveMenuItem(
          actor: widget.actor,
          id: entry['id']! as String,
          pricePaise: entry['price_paise']! as int,
          taxRateBasisPoints: reviewItems
              .firstWhere((item) => item.id == entry['id']! as String)
              .taxRateBasisPoints,
        );
      }
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Approved ${result.length} imported menu items.')),
      );
      await load();
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Bulk review stopped: $e. Successfully approved items remain approved.')),
      );
      await load();
    }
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

  Future<void> openMenuCustomization() async {
    if (!widget.actor.can(PosPermission.manageMenu)) return;
    String query = '';
    await showDialog<void>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (dialogContext, refresh) {
          final filtered = items.where((item) =>
            item.name.toLowerCase().contains(query.toLowerCase())).toList();
          return AlertDialog(
            title: const Text('Menu variations & add-ons'),
            content: SizedBox(
              width: 520,
              height: 560,
              child: Column(
                children: [
                  const Align(
                    alignment: Alignment.centerLeft,
                    child: Text('Choose a menu item to configure its sizes, variants and add-ons.'),
                  ),
                  const SizedBox(height: 12),
                  TextField(
                    decoration: const InputDecoration(
                      prefixIcon: Icon(Icons.search),
                      labelText: 'Search menu items',
                    ),
                    onChanged: (value) => refresh(() => query = value),
                  ),
                  const SizedBox(height: 8),
                  Expanded(
                    child: filtered.isEmpty
                      ? const Center(child: Text('No matching menu items.'))
                      : ListView.separated(
                          itemCount: filtered.length,
                          separatorBuilder: (_, __) => const Divider(height: 1),
                          itemBuilder: (_, index) {
                            final item = filtered[index];
                            return ListTile(
                              title: Text(item.name),
                              subtitle: Text('${money(item.pricePaise)} • ${item.isVegetarian ? 'Veg' : 'Non-veg'}'),
                              trailing: const Icon(Icons.chevron_right),
                              onTap: () {
                                Navigator.pop(dialogContext);
                                configureModifiers(item);
                              },
                            );
                          },
                        ),
                  ),
                ],
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(dialogContext),
                child: const Text('Close'),
              ),
            ],
          );
        },
      ),
    );
  }

  Future<void> configureModifiers(MenuItem item) async {
    if (!widget.actor.can(PosPermission.manageMenu)) return;
    late Future<void> Function() manageGroups;
    Future<void> editOption(MenuModifierGroup group, [MenuModifierOption? option]) async {
      final name = TextEditingController(text: option?.name ?? '');
      final price = TextEditingController(text: ((option?.priceDeltaPaise ?? 0) / 100).toStringAsFixed(2));
      final order = TextEditingController(text: (option?.sortOrder ?? 0).toString());
      bool available = option?.isAvailable ?? true;
      String? error;
      final saved = await showDialog<bool>(context: context, builder: (dialogContext) =>
        StatefulBuilder(builder: (dialogContext, setDialog) => AlertDialog(
          title: Text(option == null ? 'Add option • ${group.name}' : 'Edit option • ${group.name}'),
          content: Column(mainAxisSize: MainAxisSize.min, children: [
            TextField(controller: name, decoration: const InputDecoration(labelText: 'Option name')),
            TextField(controller: price, keyboardType: const TextInputType.numberWithOptions(decimal: true), decoration: const InputDecoration(labelText: 'Additional price (₹)')),
            TextField(controller: order, keyboardType: TextInputType.number, decoration: const InputDecoration(labelText: 'Display order')),
            SwitchListTile(contentPadding: EdgeInsets.zero, title: const Text('Available for ordering'), value: available, onChanged: (v) => setDialog(() => available = v)),
            if (error != null) Text(error!, style: TextStyle(color: Theme.of(dialogContext).colorScheme.error)),
          ]),
          actions: [
            TextButton(onPressed: () => Navigator.pop(dialogContext, false), child: const Text('Cancel')),
            FilledButton(onPressed: () async {
              final paise = parsePrice(price.text);
              final sort = int.tryParse(order.text);
              if (name.text.trim().isEmpty || paise == null || sort == null || sort < 0) {
                setDialog(() => error = 'Enter a name, valid price and non-negative display order.');
                return;
              }
              try {
                await customizationRepo.saveOption(actor: widget.actor, id: option?.id,
                  groupId: group.id, name: name.text, priceDeltaPaise: paise,
                  isAvailable: available, sortOrder: sort);
                if (dialogContext.mounted) Navigator.pop(dialogContext, true);
              } catch (e) { setDialog(() => error = e.toString()); }
            }, child: const Text('Save option')),
          ],
        )));
      name.dispose(); price.dispose(); order.dispose();
      if (saved == true) await manageGroups();
    }

    Future<void> editGroup([MenuModifierGroup? group]) async {
      final name = TextEditingController(text: group?.name ?? '');
      final min = TextEditingController(text: (group?.selectionMin ?? (group?.type == 'variant' ? 1 : 0)).toString());
      final max = TextEditingController(text: (group?.selectionMax ?? 1).toString());
      String type = group?.type ?? 'addon';
      bool active = group?.isActive ?? true;
      String? error;
      final saved = await showDialog<bool>(context: context, builder: (dialogContext) =>
        StatefulBuilder(builder: (dialogContext, setDialog) => AlertDialog(
          title: Text(group == null ? 'Create modifier group' : 'Edit modifier group'),
          content: Column(mainAxisSize: MainAxisSize.min, children: [
            TextField(controller: name, decoration: const InputDecoration(labelText: 'Group name')),
            DropdownButtonFormField<String>(initialValue: type,
              decoration: const InputDecoration(labelText: 'Group type'),
              items: const [DropdownMenuItem(value: 'variant', child: Text('Variant / size')),
                DropdownMenuItem(value: 'addon', child: Text('Add-on / extra ingredient'))],
              onChanged: (v) => setDialog(() { if (v != null) { type = v; if (type == 'variant') { min.text = '1'; max.text = '1'; } } })),
            Row(children: [
              Expanded(child: TextField(controller: min, keyboardType: TextInputType.number, decoration: const InputDecoration(labelText: 'Minimum selections'))),
              const SizedBox(width: 8),
              Expanded(child: TextField(controller: max, keyboardType: TextInputType.number, decoration: const InputDecoration(labelText: 'Maximum selections'))),
            ]),
            SwitchListTile(contentPadding: EdgeInsets.zero, title: const Text('Active'), value: active, onChanged: (v) => setDialog(() => active = v)),
            if (error != null) Text(error!, style: TextStyle(color: Theme.of(dialogContext).colorScheme.error)),
          ]),
          actions: [
            TextButton(onPressed: () => Navigator.pop(dialogContext, false), child: const Text('Cancel')),
            FilledButton(onPressed: () async {
              final minimum = int.tryParse(min.text), maximum = int.tryParse(max.text);
              if (name.text.trim().isEmpty || minimum == null || maximum == null ||
                  minimum < 0 || maximum < minimum || maximum > 50 ||
                  (type == 'variant' && maximum != 1)) {
                setDialog(() => error = 'Enter valid selection limits. Variants allow exactly one selection.');
                return;
              }
              try {
                await customizationRepo.saveGroup(actor: widget.actor, id: group?.id,
                  name: name.text, type: type, selectionMin: minimum,
                  selectionMax: maximum, isActive: active);
                if (dialogContext.mounted) Navigator.pop(dialogContext, true);
              } catch (e) { setDialog(() => error = e.toString()); }
            }, child: const Text('Save group')),
          ],
        )));
      name.dispose(); min.dispose(); max.dispose();
      if (saved == true) await manageGroups();
    }

    manageGroups = () async {
      if (!mounted) return;
      await showDialog<void>(context: context, builder: (dialogContext) =>
        StatefulBuilder(builder: (dialogContext, refresh) => FutureBuilder<List<List<MenuModifierGroup>>>(
          future: Future.wait([customizationRepo.getGroups(), customizationRepo.getGroups(menuItemId: item.id)]),
          builder: (dialogContext, snapshot) {
            if (snapshot.connectionState != ConnectionState.done) {
              return const AlertDialog(content: SizedBox(height: 90, child: Center(child: CircularProgressIndicator())));
            }
            if (snapshot.hasError) return AlertDialog(title: const Text('Modifier groups'), content: Text(snapshot.error.toString()));
            final allGroups = snapshot.data![0];
            final assignedIds = snapshot.data![1].map((g) => g.id).toSet();
            return AlertDialog(
              title: Text('Variants & add-ons • ${item.name}'),
              content: SizedBox(width: 520, child: SingleChildScrollView(child: Column(
                mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  for (final group in allGroups) Card(child: ExpansionTile(
                    title: Text(group.name),
                    subtitle: Text('${group.type == 'variant' ? 'Variant / size' : 'Add-on'} • Select ${group.selectionMin}–${group.selectionMax}'),
                    trailing: IconButton(tooltip: 'Edit group', icon: const Icon(Icons.edit_outlined),
                      onPressed: () async { Navigator.pop(dialogContext); await editGroup(group); }),
                    children: [
                      SwitchListTile(title: const Text('Assigned to this menu item'),
                        value: assignedIds.contains(group.id),
                        onChanged: (value) async {
                          try { await customizationRepo.assignGroup(actor: widget.actor, menuItemId: item.id,
                            groupId: group.id, assigned: value); refresh(() {}); }
                          catch (e) { if (!mounted) return; ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(e.toString()))); }
                        }),
                      FutureBuilder<List<MenuModifierOption>>(future: customizationRepo.getOptions(group.id),
                        builder: (ctx, optionsSnapshot) {
                          if (optionsSnapshot.connectionState != ConnectionState.done) return const Padding(padding: EdgeInsets.all(12), child: CircularProgressIndicator());
                          if (optionsSnapshot.hasError) return Text(optionsSnapshot.error.toString());
                          final options = optionsSnapshot.data ?? const <MenuModifierOption>[];
                          return Column(children: [
                            for (final option in options) ListTile(
                              dense: true, title: Text(option.name),
                              subtitle: Text('${money(option.priceDeltaPaise)} extra • Order ${option.sortOrder}'),
                              leading: Switch(value: option.isAvailable, onChanged: (value) async {
                                try { await customizationRepo.setOptionAvailability(actor: widget.actor, optionId: option.id, available: value); refresh(() {}); }
                                catch (e) { if (!mounted) return; ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(e.toString()))); }
                              }),
                              trailing: IconButton(icon: const Icon(Icons.edit_outlined), onPressed: () async {
                                Navigator.pop(dialogContext); await editOption(group, option);
                              }),
                            ),
                            Align(alignment: Alignment.centerLeft, child: TextButton.icon(
                              onPressed: () async { Navigator.pop(dialogContext); await editOption(group); },
                              icon: const Icon(Icons.add), label: const Text('Add option')),
                            ),
                          ]);
                        }),
                    ],
                  )),
                  if (allGroups.isEmpty) const Text('No modifier groups yet. Create a Size, Spice Level or Extra Ingredients group.'),
                ],
              ))),
              actions: [
                TextButton(onPressed: () => Navigator.pop(dialogContext), child: const Text('Close')),
                FilledButton.icon(onPressed: () async { Navigator.pop(dialogContext); await editGroup(); },
                  icon: const Icon(Icons.add), label: const Text('New group')),
              ],
            );
          },
        )));
    };
    await manageGroups();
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
            OutlinedButton.icon(onPressed: openMenuCustomization, icon: const Icon(Icons.tune), label: const Text('Variations & add-ons')),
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
          subtitle: const Text('Imported items stay out of billing until verified. Review individually or review the full batch.'),
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 4),
              child: Align(
                alignment: Alignment.centerRight,
                child: FilledButton.icon(
                  onPressed: reviewAllItems,
                  icon: const Icon(Icons.fact_check_outlined),
                  label: const Text('Review all items'),
                ),
              ),
            ),
            ...reviewItems.map((item) => ListTile(
            title: Text(item.name),
            subtitle: Text('Page ${item.sourcePage ?? '—'} • Current transcribed price ${money(item.pricePaise)} • GST ${item.taxRateBasisPoints / 100}%'),
            trailing: FilledButton.tonal(onPressed: () => reviewItem(item), child: const Text('Review')),
          )),
          ],
        ),
      ),
      Expanded(child: loading ? const Center(child: CircularProgressIndicator()) : error != null ? Center(child: Text(error!)) : items.isEmpty
        ? const Center(child: Text('No menu items yet. Add your first item.'))
        : ListView.builder(itemCount: items.length, itemBuilder: (ctx, i) {
          final item = items[i];
          final matches = categories.where((c) => c.id == item.categoryId).toList();
          final categoryName = matches.isEmpty ? 'Uncategorised' : matches.first.name;
          return Card(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(8, 4, 8, 8),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  ListTile(
                    contentPadding: const EdgeInsets.symmetric(horizontal: 8),
                    leading: Icon(Icons.circle, size: 14, color: item.isVegetarian ? Colors.green : Colors.red),
                    isThreeLine: true,
                    title: Text(item.name, maxLines: 2, overflow: TextOverflow.ellipsis),
                    subtitle: Text(
                      '$categoryName • GST ${item.taxRateBasisPoints / 100}% • ${item.isAvailable ? 'Available' : 'Unavailable'}${item.sku == null ? '' : ' • SKU ${item.sku}'}${item.needsReview ? ' • REVIEW REQUIRED' : ''}',
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                    ),
                    trailing: SizedBox(
                      width: 88,
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.end,
                        children: [
                          if (item.needsReview)
                            const Tooltip(
                              message: 'Verify imported item details before use',
                              child: Icon(Icons.warning_amber_rounded, color: Colors.deepOrange),
                            ),
                          FittedBox(
                            fit: BoxFit.scaleDown,
                            child: Text(money(item.pricePaise), style: Theme.of(context).textTheme.titleSmall),
                          ),
                        ],
                      ),
                    ),
                  ),
                  if (widget.actor.can(PosPermission.manageMenu) ||
                      widget.actor.can(PosPermission.deleteMenuItems))
                    Padding(
                      padding: const EdgeInsets.only(left: 48),
                      child: Wrap(
                        spacing: 8,
                        runSpacing: 4,
                        children: [
                          if (widget.actor.can(PosPermission.manageMenu))
                            TextButton.icon(
                              onPressed: () => editItem(item),
                              icon: const Icon(Icons.edit_outlined),
                              label: const Text('Edit details'),
                            ),
                          if (widget.actor.can(PosPermission.deleteMenuItems))
                            TextButton.icon(
                              onPressed: () => deleteItem(item),
                              icon: const Icon(Icons.delete_outline),
                              label: const Text('Delete'),
                            ),
                        ],
                      ),
                    ),
                ],
              ),
            ),
          );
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


class _BulkMenuReviewDialog extends StatefulWidget {
  const _BulkMenuReviewDialog({required this.items});
  final List<MenuItem> items;

  @override
  State<_BulkMenuReviewDialog> createState() => _BulkMenuReviewDialogState();
}

class _BulkMenuReviewDialogState extends State<_BulkMenuReviewDialog> {
  late final Map<String, TextEditingController> prices;
  String? validation;

  @override
  void initState() {
    super.initState();
    prices = {
      for (final item in widget.items)
        item.id: TextEditingController(
          text: (item.pricePaise / 100).toStringAsFixed(2),
        ),
    };
  }

  @override
  void dispose() {
    for (final controller in prices.values) {
      controller.dispose();
    }
    super.dispose();
  }

  int? _parsePrice(String input) {
    final value = input.trim();
    if (!RegExp(r'^\d+(\.\d{1,2})?
      return null;
    }
    final parts = value.split('.');
    final rupees = int.tryParse(parts[0]);
    if (rupees == null || rupees < 0) return null;
    final paise = parts.length == 1
        ? 0
        : int.parse(parts[1].padRight(2, '0'));
    return rupees * 100 + paise;
  }

  @override
  Widget build(BuildContext context) {
    final screen = MediaQuery.sizeOf(context);
    final dialogWidth = (screen.width - 32).clamp(280.0, 560.0);
    final dialogHeight = (screen.height * 0.62).clamp(240.0, 520.0);
    return AlertDialog(
      insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 20),
      title: Text('Review imported items (${widget.items.length})'),
      content: SizedBox(
        width: dialogWidth,
        height: dialogHeight,
        child: Column(
          children: [
            const Text(
              'Verify each menu price below. Tax settings are managed separately. Nothing is approved until you tap Approve all.',
            ),
            const SizedBox(height: 8),
            Expanded(
              child: ListView.separated(
                keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
                itemCount: widget.items.length,
                separatorBuilder: (_, __) => const Divider(height: 16),
                itemBuilder: (context, index) {
                  final item = widget.items[index];
                  return Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        item.name,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: Theme.of(context).textTheme.titleSmall,
                      ),
                      Text('Source page: ${item.sourcePage ?? 'Unknown'}'),
                      const SizedBox(height: 6),
                      TextField(
                        controller: prices[item.id],
                        keyboardType: const TextInputType.numberWithOptions(
                          decimal: true,
                        ),
                        decoration: const InputDecoration(
                          labelText: 'Verified price (₹)',
                        ),
                      ),
                    ],
                  );
                },
              ),
            ),
            if (validation != null)
              Align(
                alignment: Alignment.centerLeft,
                child: Text(
                  validation!,
                  style: TextStyle(color: Theme.of(context).colorScheme.error),
                ),
              ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Cancel'),
        ),
        FilledButton(
          onPressed: () {
            final approvals = <Map<String, Object?>>[];
            for (final item in widget.items) {
              final price = _parsePrice(prices[item.id]!.text);
              if (price == null) {
                setState(() {
                  validation = 'Enter a valid price for ${item.name}.';
                });
                return;
              }
              approvals.add({'id': item.id, 'price_paise': price});
            }
            Navigator.pop(context, approvals);
          },
          child: const Text('Approve all'),
        ),
      ],
    );
  }
}
).hasMatch(value)) {
      return null;
    }
    final parts = value.split('.');
    final rupees = int.tryParse(parts[0]);
    if (rupees == null || rupees < 0) return null;
    final paise = parts.length == 1
        ? 0
        : int.parse(parts[1].padRight(2, '0'));
    return rupees * 100 + paise;
  }

  @override
  Widget build(BuildContext context) {
    final screen = MediaQuery.sizeOf(context);
    final dialogWidth = (screen.width - 32).clamp(280.0, 560.0);
    final dialogHeight = (screen.height * 0.62).clamp(240.0, 520.0);
    return AlertDialog(
      insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 20),
      title: Text('Review imported items (${widget.items.length})'),
      content: SizedBox(
        width: dialogWidth,
        height: dialogHeight,
        child: Column(
          children: [
            const Text(
              'Verify each menu price below. Tax settings are managed separately. Nothing is approved until you tap Approve all.',
            ),
            const SizedBox(height: 8),
            Expanded(
              child: ListView.separated(
                keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
                itemCount: widget.items.length,
                separatorBuilder: (_, __) => const Divider(height: 16),
                itemBuilder: (context, index) {
                  final item = widget.items[index];
                  return Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        item.name,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: Theme.of(context).textTheme.titleSmall,
                      ),
                      Text('Source page: ${item.sourcePage ?? 'Unknown'}'),
                      const SizedBox(height: 6),
                      TextField(
                        controller: prices[item.id],
                        keyboardType: const TextInputType.numberWithOptions(
                          decimal: true,
                        ),
                        decoration: const InputDecoration(
                          labelText: 'Verified price (₹)',
                        ),
                      ),
                    ],
                  );
                },
              ),
            ),
            if (validation != null)
              Align(
                alignment: Alignment.centerLeft,
                child: Text(
                  validation!,
                  style: TextStyle(color: Theme.of(context).colorScheme.error),
                ),
              ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Cancel'),
        ),
        FilledButton(
          onPressed: () {
            final approvals = <Map<String, Object?>>[];
            for (final item in widget.items) {
              final price = _parsePrice(prices[item.id]!.text);
              if (price == null) {
                setState(() {
                  validation = 'Enter a valid price for ${item.name}.';
                });
                return;
              }
              approvals.add({'id': item.id, 'price_paise': price});
            }
            Navigator.pop(context, approvals);
          },
          child: const Text('Approve all'),
        ),
      ],
    );
  }
}
