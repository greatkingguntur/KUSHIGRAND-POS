import 'dart:async';
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:sqflite/sqflite.dart' show ConflictAlgorithm;

import '../data/app_database.dart';
import '../data/auth_repository.dart';
import '../data/dining_table_repository.dart';
import '../data/menu_customization_repository.dart';
import '../data/menu_repository.dart';

/// Customer-facing kiosk catalogue and cart. Order submission is intentionally
/// deferred to the ordering PR; this screen never exposes staff navigation.
class KioskPage extends StatefulWidget {
  const KioskPage({super.key, required this.actor, this.dedicatedMode = false});
  final AuthSession actor;
  final bool dedicatedMode;

  @override
  State<KioskPage> createState() => _KioskPageState();
}

class _KioskCartLine {
  _KioskCartLine({
    required this.item,
    required this.optionIds,
    required this.optionNames,
    required this.modifierPaise,
    required this.notes,
  });

  final MenuItem item;
  final List<String> optionIds;
  final List<String> optionNames;
  final int modifierPaise;
  final String notes;
  int quantity = 1;

  int get totalPaise => (item.pricePaise + modifierPaise) * quantity;
  String get key => '${item.id}:${([...optionIds]..sort()).join(',')}:${notes.trim()}';
}

class _KioskPageState extends State<KioskPage> {
  final _menu = MenuRepository(AppDatabase.instance);
  final _customizations = MenuCustomizationRepository(AppDatabase.instance);
  final _tables = DiningTableRepository(AppDatabase.instance);
  final _search = TextEditingController();
  final Map<String, _KioskCartLine> _cart = {};

  List<MenuCategory> _categories = [];
  List<MenuItem> _items = [];
  List<Map<String, Object?>> _availableTables = [];
  String? _categoryId;
  String _orderType = 'takeaway';
  String? _tableId;
  String _outletLabel = 'Restaurant';
  bool _enabled = true;
  bool _loading = true;
  String? _error;
  Timer? _idleTimer;

  @override
  void initState() {
    super.initState();
    _load();
    _search.addListener(() { if (mounted) setState(() {}); });
    _resetIdleTimer();
  }

  @override
  void dispose() {
    _idleTimer?.cancel();
    _search.dispose();
    super.dispose();
  }

  void _resetIdleTimer() {
    _idleTimer?.cancel();
    _idleTimer = Timer(const Duration(minutes: 3), () {
      if (!mounted) return;
      setState(() {
        _cart.clear();
        _search.clear();
        _categoryId = null;
        _orderType = 'takeaway';
        _tableId = null;
      });
    });
  }

  Future<void> _load() async {
    setState(() { _loading = true; _error = null; });
    try {
      final db = await AppDatabase.instance.database;
      final settings = await db.query('kiosk_settings', where: "id = 'default'", limit: 1);
      if (settings.isNotEmpty) {
        _enabled = settings.single['is_enabled'] == 1;
        _outletLabel = (settings.single['outlet_label'] as String?)?.trim().isNotEmpty == true
            ? settings.single['outlet_label'] as String
            : (widget.actor.restaurantName ?? 'Restaurant');
      } else {
        _outletLabel = widget.actor.restaurantName ?? 'Restaurant';
      }
      final categories = await _menu.getCategories(actor: widget.actor, activeOnly: true);
      final items = await _menu.getMenuItems(
        actor: widget.actor,
        categoryId: _categoryId,
        availableOnly: true,
      );
      List<Map<String, Object?>> tables = [];
      if (widget.actor.can(PosPermission.viewTables)) {
        try {
          tables = (await _tables.getTables(actor: widget.actor))
              .where((row) => row['active_order_id'] == null)
              .toList();
        } catch (_) {
          tables = [];
        }
      }
      if (!mounted) return;
      setState(() {
        _categories = categories;
        _items = items;
        _availableTables = tables;
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() { _error = e.toString(); _loading = false; });
    }
  }

  String _money(int paise) =>
      '₹${(paise ~/ 100)}.${(paise % 100).toString().padLeft(2, '0')}';

  List<MenuItem> get _visibleItems {
    final query = _search.text.trim().toLowerCase();
    return _items.where((item) {
      final matchesCategory = _categoryId == null || item.categoryId == _categoryId;
      final matchesSearch = query.isEmpty ||
          item.name.toLowerCase().contains(query) ||
          (item.description ?? '').toLowerCase().contains(query);
      return matchesCategory && matchesSearch && item.isAvailable;
    }).toList();
  }

  Future<void> _addItem(MenuItem item) async {
    _resetIdleTimer();
    final groups = await _customizations.getGroups(
      actor: widget.actor, menuItemId: item.id, activeOnly: true,
    );
    final options = <String, List<MenuModifierOption>>{};
    for (final group in groups) {
      options[group.id] = await _customizations.getOptions(
        actor: widget.actor, groupId: group.id, availableOnly: true,
      );
    }

    if (!mounted) return;
    final result = await showDialog<Map<String, Object?>>(
      context: context,
      builder: (_) => _KioskCustomizeDialog(item: item, groups: groups, options: options),
    );
    if (result == null || !mounted) return;
    final line = _KioskCartLine(
      item: item,
      optionIds: List<String>.from(result['ids']! as List),
      optionNames: List<String>.from(result['names']! as List),
      modifierPaise: result['price']! as int,
      notes: result['notes']! as String,
    );
    setState(() {
      final existing = _cart[line.key];
      if (existing == null) {
        _cart[line.key] = line;
      } else {
        existing.quantity++;
      }
    });
  }

  Future<void> _configure() async {
    if (!widget.actor.isOwner) return;
    final label = TextEditingController(text: _outletLabel);
    bool enabled = _enabled;
    final saved = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, refresh) => AlertDialog(
          title: const Text('Kiosk settings'),
          content: SizedBox(width: 380, child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('Enable customer kiosk'),
                value: enabled,
                onChanged: (value) => refresh(() => enabled = value),
              ),
              TextField(
                controller: label,
                decoration: const InputDecoration(
                  labelText: 'Outlet / kiosk display name',
                  helperText: 'This kiosk remains assigned to the signed-in restaurant.',
                ),
              ),
            ],
          )),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
            FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Save')),
          ],
        ),
      ),
    );
    if (saved == true) {
      final cleanLabel = label.text.trim();
      final db = await AppDatabase.instance.database;
      await db.insert('kiosk_settings', {
        'id': 'default',
        'restaurant_id': widget.actor.restaurantId,
        'outlet_label': cleanLabel.isEmpty ? 'Restaurant' : cleanLabel,
        'is_enabled': enabled ? 1 : 0,
        'updated_at_utc_ms': DateTime.now().toUtc().millisecondsSinceEpoch,
      }, conflictAlgorithm: ConflictAlgorithm.replace);
      if (!mounted) return;
      setState(() {
        _enabled = enabled;
        _outletLabel = cleanLabel.isEmpty ? 'Restaurant' : cleanLabel;
        if (!enabled) _cart.clear();
      });
    }
    label.dispose();
  }

  int get _cartTotal => _cart.values.fold<int>(0, (sum, line) => sum + line.totalPaise);
  int get _cartCount => _cart.values.fold<int>(0, (sum, line) => sum + line.quantity);

  Future<void> _selectTable() async {
    if (_availableTables.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('No available dining tables are configured.')),
      );
      return;
    }
    final selected = await showModalBottomSheet<String>(
      context: context,
      showDragHandle: true,
      builder: (ctx) => SafeArea(child: ListView(
        shrinkWrap: true,
        children: [
          const ListTile(title: Text('Choose your table')),
          for (final table in _availableTables)
            ListTile(
              leading: const Icon(Icons.table_restaurant_outlined),
              title: Text(table['name'] as String),
              subtitle: Text('Seats ${table['capacity']}'),
              onTap: () => Navigator.pop(ctx, table['id'] as String),
            ),
        ],
      )),
    );
    if (selected != null && mounted) setState(() => _tableId = selected);
  }

  void _showCart() {
    _resetIdleTimer();
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, refresh) => SafeArea(
          child: Padding(
            padding: EdgeInsets.fromLTRB(20, 8, 20, MediaQuery.viewInsetsOf(ctx).bottom + 20),
            child: SizedBox(
              height: MediaQuery.sizeOf(ctx).height * .72,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text('Your order', style: Theme.of(ctx).textTheme.headlineSmall),
                  const SizedBox(height: 12),
                  Expanded(child: _cart.isEmpty
                    ? const Center(child: Text('Your cart is empty.'))
                    : ListView(children: _cart.values.map((line) => ListTile(
                        contentPadding: EdgeInsets.zero,
                        title: Text(line.item.name),
                        subtitle: Text([
                          if (line.optionNames.isNotEmpty) line.optionNames.join(', '),
                          if (line.notes.isNotEmpty) line.notes,
                        ].join(' · ')),
                        trailing: Row(mainAxisSize: MainAxisSize.min, children: [
                          IconButton(
                            onPressed: () => refresh(() {
                              if (line.quantity > 1) {
                                line.quantity--;
                              } else {
                                _cart.remove(line.key);
                              }
                              setState(() {});
                            }),
                            icon: const Icon(Icons.remove_circle_outline),
                          ),
                          Text('${line.quantity}'),
                          IconButton(
                            onPressed: () => refresh(() { line.quantity++; setState(() {}); }),
                            icon: const Icon(Icons.add_circle_outline),
                          ),
                          Text(_money(line.totalPaise)),
                        ]),
                      )).toList())),
                  const Divider(),
                  SegmentedButton<String>(
                    segments: const [
                      ButtonSegment(value: 'dine_in', label: Text('Dine-in'), icon: Icon(Icons.table_restaurant)),
                      ButtonSegment(value: 'takeaway', label: Text('Takeaway'), icon: Icon(Icons.shopping_bag_outlined)),
                    ],
                    selected: {_orderType},
                    onSelectionChanged: (value) => refresh(() {
                      _orderType = value.first;
                      if (_orderType != 'dine_in') _tableId = null;
                    }),
                  ),
                  if (_orderType == 'dine_in') ...[
                    const SizedBox(height: 8),
                    OutlinedButton.icon(
                      onPressed: () async { await _selectTable(); refresh(() {}); },
                      icon: const Icon(Icons.table_restaurant),
                      label: Text(_tableId == null
                        ? 'Select table'
                        : 'Table ${_availableTables.firstWhere((t) => t['id'] == _tableId, orElse: () => {'name': 'Selected table'})['name']}'),
                    ),
                  ],
                  const SizedBox(height: 12),
                  Row(children: [
                    const Expanded(child: Text('Estimated subtotal')),
                    Text(_money(_cartTotal), style: Theme.of(ctx).textTheme.titleLarge),
                  ]),
                  const SizedBox(height: 8),
                  const Text(
                    'Order submission and payment will be enabled in Kiosk PR2.',
                    textAlign: TextAlign.center,
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final wide = MediaQuery.sizeOf(context).width >= 900;
    return GestureDetector(
      behavior: HitTestBehavior.translucent,
      onTap: _resetIdleTimer,
      onPanDown: (_) => _resetIdleTimer(),
      child: Scaffold(
        appBar: AppBar(
          automaticallyImplyLeading: false,
          title: Row(children: [
            SvgPicture.asset('assets/funtastik_brand_logo.svg', width: 34, height: 34,
              placeholderBuilder: (_) => const Icon(Icons.restaurant, size: 30)),
            const SizedBox(width: 10),
            Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(_outletLabel, maxLines: 1, overflow: TextOverflow.ellipsis),
              Text('Self-Service Ordering', style: Theme.of(context).textTheme.labelSmall),
            ])),
          ]),
          actions: [
            if (widget.actor.isOwner && !widget.dedicatedMode)
              IconButton(tooltip: 'Kiosk settings', onPressed: _configure, icon: const Icon(Icons.settings_outlined)),
            IconButton(
              tooltip: 'View cart',
              onPressed: _showCart,
              icon: Badge(label: Text('$_cartCount'), child: const Icon(Icons.shopping_cart_outlined)),
            ),
            const SizedBox(width: 8),
          ],
        ),
        body: !_enabled
          ? Center(child: Column(mainAxisSize: MainAxisSize.min, children: [
              const Icon(Icons.pause_circle_outline, size: 56),
              const SizedBox(height: 12),
              Text('Kiosk is currently unavailable', style: Theme.of(context).textTheme.titleLarge),
              if (widget.actor.isOwner && !widget.dedicatedMode) TextButton(onPressed: _configure, child: const Text('Configure kiosk')),
            ]))
          : _loading
            ? const Center(child: CircularProgressIndicator())
            : _error != null
              ? Center(child: Padding(
                  padding: const EdgeInsets.all(24),
                  child: Column(mainAxisSize: MainAxisSize.min, children: [
                    Text(_error!, textAlign: TextAlign.center),
                    const SizedBox(height: 12),
                    FilledButton(onPressed: _load, child: const Text('Retry')),
                  ]),
                ))
              : Column(children: [
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
                    child: TextField(
                      controller: _search,
                      decoration: InputDecoration(
                        prefixIcon: const Icon(Icons.search),
                        hintText: 'Search food and drinks',
                        border: OutlineInputBorder(borderRadius: BorderRadius.circular(16)),
                      ),
                    ),
                  ),
                  SizedBox(
                    height: 54,
                    child: ListView(
                      scrollDirection: Axis.horizontal,
                      padding: const EdgeInsets.symmetric(horizontal: 12),
                      children: [
                        Padding(padding: const EdgeInsets.symmetric(horizontal: 4),
                          child: ChoiceChip(
                            label: const Text('All items'),
                            selected: _categoryId == null,
                            onSelected: (_) => setState(() => _categoryId = null),
                          )),
                        for (final category in _categories)
                          Padding(padding: const EdgeInsets.symmetric(horizontal: 4),
                            child: ChoiceChip(
                              label: Text(category.name),
                              selected: _categoryId == category.id,
                              onSelected: (_) => setState(() => _categoryId = category.id),
                            )),
                      ],
                    ),
                  ),
                  Expanded(child: _visibleItems.isEmpty
                    ? const Center(child: Text('No available menu items found.'))
                    : GridView.builder(
                        padding: const EdgeInsets.all(16),
                        gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                          crossAxisCount: wide ? 4 : 2,
                          crossAxisSpacing: 14,
                          mainAxisSpacing: 14,
                          childAspectRatio: wide ? 1.12 : .82,
                        ),
                        itemCount: _visibleItems.length,
                        itemBuilder: (ctx, index) {
                          final item = _visibleItems[index];
                          return Card(
                            clipBehavior: Clip.antiAlias,
                            child: InkWell(
                              onTap: () => _addItem(item),
                              child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                                Expanded(child: item.imageUrl != null && item.imageUrl!.isNotEmpty
                                  ? Image.network(item.imageUrl!, fit: BoxFit.cover,
                                      errorBuilder: (_, __, ___) => _photoPlaceholder())
                                  : _photoPlaceholder()),
                                Padding(
                                  padding: const EdgeInsets.fromLTRB(12, 8, 12, 12),
                                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                                    Row(children: [
                                      Icon(Icons.circle, size: 10,
                                        color: item.isVegetarian ? Colors.green : Colors.red),
                                      const SizedBox(width: 6),
                                      Expanded(child: Text(item.name, maxLines: 1, overflow: TextOverflow.ellipsis,
                                        style: Theme.of(context).textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w700))),
                                    ]),
                                    if ((item.description ?? '').isNotEmpty)
                                      Text(item.description!, maxLines: 2, overflow: TextOverflow.ellipsis,
                                        style: Theme.of(context).textTheme.bodySmall),
                                    const SizedBox(height: 5),
                                    Text(_money(item.pricePaise), style: Theme.of(context).textTheme.titleMedium),
                                  ]),
                                ),
                              ]),
                            ),
                          );
                        },
                      )),
                  if (_cart.isNotEmpty)
                    SafeArea(top: false, child: Padding(
                      padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
                      child: FilledButton.icon(
                        onPressed: _showCart,
                        icon: const Icon(Icons.shopping_bag_outlined),
                        label: Text('View cart · $_cartCount items · ${_money(_cartTotal)}'),
                      ),
                    )),
                ]),
      ),
    );
  }

  Widget _photoPlaceholder() => Container(
    color: Theme.of(context).colorScheme.surfaceContainerHighest,
    child: const Center(child: Icon(Icons.restaurant_menu, size: 44)),
  );
}

class _KioskCustomizeDialog extends StatefulWidget {
  const _KioskCustomizeDialog({
    required this.item,
    required this.groups,
    required this.options,
  });

  final MenuItem item;
  final List<MenuModifierGroup> groups;
  final Map<String, List<MenuModifierOption>> options;

  @override
  State<_KioskCustomizeDialog> createState() => _KioskCustomizeDialogState();
}

class _KioskCustomizeDialogState extends State<_KioskCustomizeDialog> {
  final Map<String, List<MenuModifierOption>> _selected = {};
  final _notes = TextEditingController();
  String? _validation;

  @override
  void initState() {
    super.initState();
    for (final group in widget.groups) {
      _selected[group.id] = [];
    }
  }

  @override
  void dispose() {
    _notes.dispose();
    super.dispose();
  }

  void _submit() {
    for (final group in widget.groups) {
      final count = _selected[group.id]!.length;
      if (count < group.selectionMin || count > group.selectionMax) {
        setState(() => _validation =
          '${group.name}: select ${group.selectionMin}–${group.selectionMax} option(s).');
        return;
      }
    }
    final chosen = _selected.values.expand((values) => values).toList();
    Navigator.pop(context, {
      'ids': chosen.map((option) => option.id).toList(),
      'names': chosen.map((option) => option.name).toList(),
      'price': chosen.fold<int>(0, (sum, option) => sum + option.priceDeltaPaise),
      'notes': _notes.text.trim(),
    });
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: Text('Customize ${widget.item.name}'),
    content: SizedBox(
      width: 480,
      child: SingleChildScrollView(child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          for (final group in widget.groups) ...[
            Text(group.name, style: Theme.of(context).textTheme.titleSmall),
            Text(group.selectionMin == group.selectionMax
              ? 'Select ${group.selectionMin}'
              : 'Select ${group.selectionMin}–${group.selectionMax}'),
            for (final option in widget.options[group.id] ?? const <MenuModifierOption>[])
              CheckboxListTile(
                contentPadding: EdgeInsets.zero,
                title: Text(option.name),
                subtitle: Text(option.priceDeltaPaise == 0
                  ? 'No extra charge'
                  : '+₹${(option.priceDeltaPaise / 100).toStringAsFixed(2)}'),
                value: _selected[group.id]!.any((value) => value.id == option.id),
                onChanged: (checked) => setState(() {
                  if (checked == true) {
                    if (_selected[group.id]!.length < group.selectionMax) {
                      _selected[group.id]!.add(option);
                    }
                  } else {
                    _selected[group.id]!.removeWhere((value) => value.id == option.id);
                  }
                }),
              ),
            const Divider(),
          ],
          TextField(
            controller: _notes,
            maxLines: 2,
            decoration: const InputDecoration(
              labelText: 'Ingredient preferences / special instructions',
              hintText: 'e.g. no onion, less spicy',
            ),
          ),
          if (_validation != null)
            Padding(padding: const EdgeInsets.only(top: 8),
              child: Text(_validation!, style: TextStyle(color: Theme.of(context).colorScheme.error))),
        ],
      )),
    ),
    actions: [
      TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
      FilledButton(onPressed: _submit, child: const Text('Add to cart')),
    ],
  );
}
