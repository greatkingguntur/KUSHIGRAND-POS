// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

/// Native room-service ordering using the existing atomic hotel food-order RPC.
class HotelRoomServicePage extends StatefulWidget {
  const HotelRoomServicePage({super.key, required this.hotelId, required this.restaurantId});
  final String hotelId;
  final String restaurantId;
  @override
  State<HotelRoomServicePage> createState() => _HotelRoomServicePageState();
}

class _HotelRoomServicePageState extends State<HotelRoomServicePage> {
  final _client = Supabase.instance.client;
  final _notes = TextEditingController();
  late Future<void> _loading;
  List<Map<String, dynamic>> _stays = [];
  List<Map<String, dynamic>> _menu = [];
  List<Map<String, dynamic>> _categories = [];
  List<Map<String, dynamic>> _history = [];
  String _categoryFilter = 'all';
  bool _showUnavailable = false;
  List<Map<String, dynamic>> _optionGroups = [];
  List<Map<String, dynamic>> _menuOptions = [];
  final Map<String, int> _quantities = {};
  final Map<String, Set<String>> _selectedOptions = {};
  final Map<String, String> _specialInstructions = {};
  String? _stayId;
  bool _busy = false;
  String? _loadError;

  @override
  void initState() { super.initState(); _loading = _load(); }
  @override
  void dispose() { _notes.dispose(); super.dispose(); }

  Future<void> _load() async {
    try {
      final values = await Future.wait([
        _client.from('hotel_reservations').select('id, room_id, guest_id, status')
          .eq('hotel_id', widget.hotelId).eq('status', 'checked_in'),
        _client.from('menu_items').select('id, name, price_paise, category_id, is_available')
          .eq('restaurant_id', widget.restaurantId).order('name'),
        _client.from('hotel_rooms').select('id, room_number').eq('hotel_id', widget.hotelId),
        _client.from('hotel_guests').select('id, full_name').eq('hotel_id', widget.hotelId),
        _client.from('menu_option_groups').select('*').eq('restaurant_id', widget.restaurantId).eq('is_active', true).order('sort_order'),
        _client.from('menu_item_options').select('*').eq('restaurant_id', widget.restaurantId).eq('is_active', true).order('sort_order'),
        _client.from('menu_categories').select('id, name, sort_order, is_active')
          .eq('restaurant_id', widget.restaurantId).eq('is_active', true).order('sort_order'),
      ]);
      final rooms = {for (final r in values[2] as List) r['id'].toString(): r['room_number']?.toString() ?? '—'};
      final guests = {for (final g in values[3] as List) g['id'].toString(): g['full_name']?.toString() ?? 'Guest'};
      if (!mounted) { return; }
      setState(() {
        _stays = (values[0] as List).map((row) {
          final stay = Map<String, dynamic>.from(row as Map);
          stay['room_number'] = rooms[stay['room_id']?.toString()] ?? '—';
          stay['guest_name'] = guests[stay['guest_id']?.toString()] ?? 'Guest';
          return stay;
        }).toList();
        _menu = (values[1] as List).map((row) => Map<String, dynamic>.from(row as Map)).toList();
        _categories = (values[6] as List).map((row) => Map<String, dynamic>.from(row as Map)).toList();
        _optionGroups = (values[4] as List).map((row) => Map<String, dynamic>.from(row as Map)).toList();
        _menuOptions = (values[5] as List).map((row) => Map<String, dynamic>.from(row as Map)).toList();
        if (_stayId == null || !_stays.any((stay) => stay['id'] == _stayId)) {
          _stayId = _stays.isEmpty ? null : _stays.first['id'].toString();
        }
        _loadError = null;
      });
      await _loadHistory();
    } catch (error) {
      if (mounted) { setState(() => _loadError = error.toString()); }
      rethrow;
    }
  }

  int _itemUnitPaise(Map<String, dynamic> item) {
    final id = item['id'].toString();
    final selected = _selectedOptions[id] ?? <String>{};
    final delta = _menuOptions.where((option) => selected.contains(option['id'].toString()))
      .fold<int>(0, (sum, option) => sum + (int.tryParse(option['price_delta_paise']?.toString() ?? '') ?? 0));
    return (int.tryParse(item['price_paise']?.toString() ?? '') ?? 0) + delta;
  }

  int get _totalPaise => _menu.fold<int>(0, (total, item) =>
    total + (_itemUnitPaise(item) * (_quantities[item['id'].toString()] ?? 0)));

  String _money(Object? value) => '₹${((int.tryParse(value?.toString() ?? '') ?? 0) / 100).toStringAsFixed(2)}';

  List<Map<String, dynamic>> _groupsFor(String itemId) => _optionGroups
    .where((group) => group['menu_item_id'].toString() == itemId).toList();

  List<Map<String, dynamic>> _optionsFor(Map<String, dynamic> group) => _menuOptions
    .where((option) => option['option_group_id']?.toString() == group['id'].toString()).toList();

  bool _hasRequiredSelections() {
    for (final item in _menu) {
      final itemId = item['id'].toString();
      if ((_quantities[itemId] ?? 0) == 0) continue;
      final selected = _selectedOptions[itemId] ?? <String>{};
      for (final group in _groupsFor(itemId)) {
        final options = _optionsFor(group);
        final count = options.where((option) => selected.contains(option['id'].toString())).length;
        final minimum = int.tryParse(group['min_selections']?.toString() ?? '') ?? 0;
        final required = group['is_required'] == true;
        final effectiveMinimum = required && minimum == 0 ? 1 : minimum;
        final maximum = int.tryParse(group['max_selections']?.toString() ?? '') ?? 20;
        if (count < effectiveMinimum || count > maximum) return false;
      }
    }
    return true;
  }

  void _toggleOption(String itemId, Map<String, dynamic> group, String optionId, bool checked) {
    final selected = Set<String>.from(_selectedOptions[itemId] ?? <String>{});
    final groupOptions = _optionsFor(group).map((option) => option['id'].toString()).toSet();
    final maximum = int.tryParse(group['max_selections']?.toString() ?? '') ?? 20;
    final single = group['selection_mode'] == 'single' || maximum == 1;
    if (checked) {
      if (single) selected.removeAll(groupOptions);
      final count = selected.intersection(groupOptions).length;
      if (!single && count >= maximum) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Choose up to $maximum options in ${group['name']}.')));
        return;
      }
      selected.add(optionId);
    } else {
      selected.remove(optionId);
    }
    setState(() => _selectedOptions[itemId] = selected);
  }

  List<Map<String, dynamic>> get _visibleMenu => _menu.where((item) {
    final available = item['is_available'] == true;
    final categoryId = item['category_id']?.toString();
    return (_categoryFilter == 'all' || categoryId == _categoryFilter) &&
      (_showUnavailable || available);
  }).toList();

  Future<void> _loadHistory() async {
    final stayId = _stayId;
    if (stayId == null) { if (mounted) setState(() => _history = []); return; }
    try {
      final response = await _client.from('hotel_guest_folio_food_charges')
        .select('id, order_id, description, amount_paise, created_at')
        .eq('hotel_id', widget.hotelId).eq('reservation_id', stayId)
        .order('created_at', ascending: false).limit(50);
      final rows = (response as List).map((row) => Map<String, dynamic>.from(row as Map)).toList();
      final ids = rows.map((row) => row['order_id'].toString()).toList();
      if (ids.isNotEmpty) {
        final orders = await _client.from('restaurant_orders')
          .select('id, status, created_at, total_paise')
          .eq('restaurant_id', widget.restaurantId).inFilter('id', ids);
        final tickets = await _client.from('kitchen_tickets')
          .select('id, order_id, status, station, updated_at')
          .eq('restaurant_id', widget.restaurantId).inFilter('order_id', ids);
        final items = await _client.from('restaurant_order_items')
          .select('id, order_id, item_name, quantity, status')
          .eq('restaurant_id', widget.restaurantId).inFilter('order_id', ids);
        final orderMap = {for (final row in orders as List) row['id'].toString(): Map<String, dynamic>.from(row as Map)};
        final ticketMap = <String, List<Map<String, dynamic>>>{};
        for (final row in tickets as List) {
          final value = Map<String, dynamic>.from(row as Map);
          ticketMap.putIfAbsent(value['order_id'].toString(), () => []).add(value);
        }
        final itemMap = <String, List<Map<String, dynamic>>>{};
        for (final row in items as List) {
          final value = Map<String, dynamic>.from(row as Map);
          itemMap.putIfAbsent(value['order_id'].toString(), () => []).add(value);
        }
        for (final row in rows) {
          final id = row['order_id'].toString();
          row['order'] = orderMap[id] ?? <String, dynamic>{};
          row['tickets'] = ticketMap[id] ?? <Map<String, dynamic>>[];
          row['items'] = itemMap[id] ?? <Map<String, dynamic>>[];
        }
      }
      if (mounted) setState(() => _history = rows);
    } catch (error) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Order history could not be refreshed: $error')));
    }
  }

  Future<void> _cancelOrder(Map<String, dynamic> row) async {
    final orderId = row['order_id']?.toString();
    if (orderId == null || orderId.isEmpty || _busy) return;
    final controller = TextEditingController();
    final reason = await showDialog<String>(context: context, builder: (ctx) => AlertDialog(
      title: const Text('Cancel room-service order'),
      content: TextField(controller: controller, maxLength: 500,
        decoration: const InputDecoration(labelText: 'Cancellation reason')),
      actions: [TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Back')),
        FilledButton(onPressed: () => Navigator.pop(ctx, controller.text.trim()),
          child: const Text('Cancel order'))]));
    controller.dispose();
    if (reason == null || reason.isEmpty) return;
    setState(() => _busy = true);
    try {
      await _client.rpc('cancel_hotel_food_order', params: {
        'p_order_id': orderId, 'p_reason': reason,
      });
      await _loadHistory();
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Order cancelled and folio charge reversed.')));
    } catch (error) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Order cancellation failed: $error')));
    } finally { if (mounted) setState(() => _busy = false); }
  }

  Future<void> _submit() async {
    final stayId = _stayId;
    final items = _menu.where((item) => (_quantities[item['id'].toString()] ?? 0) > 0)
      .map((item) => <String, Object?>{
        'menu_item_id': item['id'], 'quantity': _quantities[item['id'].toString()],
        'option_ids': (_selectedOptions[item['id'].toString()] ?? <String>{}).toList(),
        'special_instructions': _specialInstructions[item['id'].toString()]?.trim() ?? '',
      }).toList();
    if (stayId == null || items.isEmpty || _busy) return;
    setState(() => _busy = true);
    try {
      final orderId = await _client.rpc('place_hotel_food_order', params: {
        'p_hotel_id': widget.hotelId, 'p_reservation_id': stayId,
        'p_items': items, 'p_notes': _notes.text.trim().isEmpty ? null : _notes.text.trim(),
      });
      if (!mounted) { return; }
      setState(() { _quantities.clear(); _selectedOptions.clear(); _specialInstructions.clear(); _notes.clear(); });
      await _loadHistory();
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('KOT sent and guest folio charged · ${orderId.toString()}')),
      );
    } catch (error) {
      if (mounted) { ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Room-service order failed: $error')),
      ); }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Room Service POS'), actions: [
      IconButton(onPressed: _busy ? null : () => setState(() => _loading = _load()),
        tooltip: 'Refresh', icon: const Icon(Icons.refresh)),
    ]),
    body: FutureBuilder<void>(future: _loading, builder: (context, snapshot) {
      if (snapshot.connectionState != ConnectionState.done) return const Center(child: CircularProgressIndicator());
      if (_loadError != null) {
        return Center(child: Padding(padding: const EdgeInsets.all(24), child: Column(
          mainAxisSize: MainAxisSize.min, children: [
            Text('Unable to load room-service data: $_loadError'),
            TextButton(onPressed: () => setState(() => _loading = _load()), child: const Text('Retry')),
          ],
        )));
      }
      if (_stays.isEmpty) {
        return const Center(child: Padding(padding: EdgeInsets.all(24),
          child: Text('No checked-in guests are available. Check in a reservation first.')));
      }
      return ListView(padding: const EdgeInsets.all(16), children: [
        Text('Occupied room / guest', style: Theme.of(context).textTheme.titleMedium),
        const SizedBox(height: 8),
        DropdownButtonFormField<String>(
          initialValue: _stayId, isExpanded: true, decoration: const InputDecoration(border: OutlineInputBorder()),
          items: _stays.map((stay) => DropdownMenuItem(value: stay['id'].toString(),
            child: Text('Room ${stay['room_number']} · ${stay['guest_name']}'))).toList(),
          onChanged: _busy ? null : (value) { setState(() => _stayId = value); _loadHistory(); },
        ),
        const SizedBox(height: 18),
        Text('Available menu', style: Theme.of(context).textTheme.titleLarge),
        Wrap(spacing: 8, runSpacing: 8, children: [
          ChoiceChip(label: const Text('All categories'), selected: _categoryFilter == 'all',
            onSelected: _busy ? null : (_) => setState(() => _categoryFilter = 'all')),
          for (final category in _categories) ChoiceChip(
            label: Text(category['name']?.toString() ?? 'Category'),
            selected: _categoryFilter == category['id'].toString(),
            onSelected: _busy ? null : (_) => setState(() => _categoryFilter = category['id'].toString())),
        ]),
        SwitchListTile(contentPadding: EdgeInsets.zero, title: const Text('Show unavailable items'),
          value: _showUnavailable, onChanged: _busy ? null : (value) => setState(() => _showUnavailable = value)),
        if (_visibleMenu.isEmpty) const Padding(padding: EdgeInsets.all(16), child: Text('No menu items match this filter.')),
        for (final item in _visibleMenu) Builder(builder: (context) {
          final id = item['id'].toString();
          final quantity = _quantities[id] ?? 0;
          final groups = _groupsFor(id);
          return Card(child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Row(children: [
                Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text(item['name']?.toString() ?? 'Menu item',
                    style: Theme.of(context).textTheme.titleMedium),
                  Text(_money(_itemUnitPaise(item))),
                  if (item['is_available'] != true) const Text('Currently unavailable', style: TextStyle(color: Colors.red)),
                ])),
                IconButton(onPressed: _busy ? null : () => setState(() {
                  if (quantity > 0) _quantities[id] = quantity - 1;
                }), icon: const Icon(Icons.remove_circle_outline)),
                Text('$quantity'),
                IconButton(onPressed: _busy || item['is_available'] != true ? null : () => setState(() {
                  if (quantity < 100) _quantities[id] = quantity + 1;
                }), icon: const Icon(Icons.add_circle_outline)),
              ]),
              if (quantity > 0) ...groups.map((group) {
                final options = _optionsFor(group);
                final selected = _selectedOptions[id] ?? <String>{};
                final required = group['is_required'] == true;
                return Padding(
                  padding: const EdgeInsets.only(top: 10),
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Text('${group['name']}${required ? ' · Required' : ' · Optional'}',
                      style: Theme.of(context).textTheme.titleSmall),
                    for (final option in options) CheckboxListTile(
                      contentPadding: EdgeInsets.zero,
                      dense: true,
                      value: selected.contains(option['id'].toString()),
                      onChanged: _busy ? null : (checked) => _toggleOption(
                        id, group, option['id'].toString(), checked ?? false),
                      title: Text(option['name']?.toString() ?? 'Option'),
                      subtitle: Text('${(int.tryParse(option['price_delta_paise']?.toString() ?? '') ?? 0) >= 0 ? '+' : ''}${_money(option['price_delta_paise'])}'),
                    ),
                  ]),
                );
              }),
              if (quantity > 0) Padding(
                padding: const EdgeInsets.only(top: 8),
                child: TextFormField(
                  key: ValueKey('room-service-note-$id'),
                  initialValue: _specialInstructions[id] ?? '',
                  enabled: !_busy,
                  maxLength: 500,
                  decoration: const InputDecoration(
                    labelText: 'Preparation instructions for this item',
                    hintText: 'e.g. less spicy, no onion',
                    border: OutlineInputBorder(),
                    isDense: true,
                  ),
                  onChanged: (value) => _specialInstructions[id] = value,
                ),
              ),
            ]),
          ));
        }),
        const SizedBox(height: 12),
        TextField(controller: _notes, maxLength: 500,
          decoration: const InputDecoration(labelText: 'Order notes', border: OutlineInputBorder())),
        const SizedBox(height: 12),
        Text('Order total: ${_money(_totalPaise)}', style: Theme.of(context).textTheme.titleLarge),
        const SizedBox(height: 12),
        FilledButton.icon(onPressed: _busy || _totalPaise <= 0 || !_hasRequiredSelections() ? null : _submit,
          icon: _busy ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))
            : const Icon(Icons.restaurant),
          label: Text(_busy ? 'Sending order…' : (!_hasRequiredSelections() ? 'Complete required menu selections' : 'Send KOT to Kitchen & charge folio'))),
        const Divider(height: 32),
        Row(children: [Expanded(child: Text('Room-service order history', style: Theme.of(context).textTheme.titleLarge)),
          IconButton(onPressed: _busy ? null : _loadHistory, icon: const Icon(Icons.refresh))]),
        if (_history.isEmpty) const Text('No room-service orders for this stay yet.'),
        for (final order in _history) Card(child: Padding(padding: const EdgeInsets.all(12), child: Column(
          crossAxisAlignment: CrossAxisAlignment.start, children: [
            Row(children: [Expanded(child: Text(order['description']?.toString() ?? 'Room-service order',
              style: Theme.of(context).textTheme.titleMedium)), Text(_money(order['amount_paise']))]),
            Text('Order ${order['order_id']} · ${order['created_at']}'),
            Text('Order status: ${order['order']?['status'] ?? 'Unavailable'}'),
            for (final ticket in (order['tickets'] as List? ?? const []))
              Text('Kitchen: ${ticket['status']} · ${ticket['station'] ?? 'Kitchen'}'),
            for (final item in (order['items'] as List? ?? const []))
              Text('${item['item_name']} × ${item['quantity']} · ${item['status']}'),
            if (order['order']?['status'] == 'submitted' &&
                (order['tickets'] as List? ?? const []).isNotEmpty &&
                (order['tickets'] as List? ?? const []).every((ticket) => ticket['status'] == 'new'))
              Align(alignment: Alignment.centerRight, child: TextButton.icon(
                onPressed: _busy ? null : () => _cancelOrder(order),
                icon: const Icon(Icons.cancel_outlined), label: const Text('Cancel order'))),
          ]))),
      ]);
    }),
  );
}
