// ignore: deprecated_member_use
// Dialog flows intentionally resume through the State's mounted lifecycle.
// ignore_for_file: use_build_context_synchronously
import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

/// Native hotel operations console. Mutations use tenant-guarded database RPCs
/// so stock, custody and work-order transitions retain their server-side audit.
class HotelOperationsPage extends StatefulWidget {
  const HotelOperationsPage({super.key, required this.hotelId});
  final String hotelId;

  @override
  State<HotelOperationsPage> createState() => _HotelOperationsPageState();
}

class _HotelOperationsPageState extends State<HotelOperationsPage>
    with SingleTickerProviderStateMixin {
  final _client = Supabase.instance.client;
  late final TabController _tabs;
  bool _busy = false;
  String? _error;
  List<Map<String, dynamic>> _laundry = [];
  List<Map<String, dynamic>> _linen = [];
  List<Map<String, dynamic>> _supplies = [];
  List<Map<String, dynamic>> _rooms = [];
  List<Map<String, dynamic>> _lost = [];
  List<Map<String, dynamic>> _requests = [];
  List<Map<String, dynamic>> _workOrders = [];
  List<Map<String, dynamic>> _checkins = [];
  List<Map<String, dynamic>> _staff = [];

  @override
  void initState() {
    super.initState();
    _tabs = TabController(length: 5, vsync: this);
    _load();
  }

  @override
  void dispose() {
    _tabs.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    setState(() { _busy = true; _error = null; });
    try {
      final values = await Future.wait([
        _client.from('hotel_laundry_orders').select('*').eq('hotel_id', widget.hotelId).order('created_at', ascending: false).limit(100),
        _client.from('hotel_linen_items').select('*').eq('hotel_id', widget.hotelId).eq('is_active', true).order('item_name'),
        _client.from('hotel_housekeeping_supplies').select('*').eq('hotel_id', widget.hotelId).eq('is_active', true).order('name'),
        _client.from('hotel_rooms').select('id,room_number').eq('hotel_id', widget.hotelId).eq('is_active', true).order('room_number'),
        _client.from('hotel_lost_found_items').select('*').eq('hotel_id', widget.hotelId).order('found_at', ascending: false).limit(100),
        _client.from('hotel_maintenance_requests').select('*').eq('hotel_id', widget.hotelId).order('reported_at', ascending: false).limit(100),
        _client.from('hotel_maintenance_work_orders').select('*').eq('hotel_id', widget.hotelId).order('created_at', ascending: false).limit(100),
        _client.from('hotel_guest_checkin_submissions').select('*').eq('hotel_id', widget.hotelId).order('created_at', ascending: false).limit(100),
        _client.from('hotel_staff_profiles').select('id,full_name,employment_status').eq('hotel_id', widget.hotelId).eq('employment_status', 'active').order('full_name'),
      ]);
      if (!mounted) return;
      setState(() {
        _laundry = _maps(values[0]); _linen = _maps(values[1]);
        _supplies = _maps(values[2]); _rooms = _maps(values[3]);
        _lost = _maps(values[4]); _requests = _maps(values[5]);
        _workOrders = _maps(values[6]); _checkins = _maps(values[7]);
        _staff = _maps(values[8]);
      });
    } catch (e) {
      if (mounted) setState(() => _error = e.toString());
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  List<Map<String, dynamic>> _maps(dynamic value) =>
      (value as List).map((e) => Map<String, dynamic>.from(e as Map)).toList();

  Future<void> _run(Future<dynamic> Function() action, String success) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await action();
      await _load();
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(success)));
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Operation failed: $e')));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  String _label(Map<String, dynamic> row, List<String> keys) {
    for (final key in keys) {
      final value = row[key];
      if (value != null && value.toString().trim().isNotEmpty) return value.toString();
    }
    return (row['id'] ?? 'Record').toString();
  }

  Future<String?> _ask(String title, {String initial = ''}) async {
    final controller = TextEditingController(text: initial);
    final result = await showDialog<String>(context: context, builder: (ctx) =>
      AlertDialog(title: Text(title), content: TextField(controller: controller, autofocus: true,
        decoration: const InputDecoration(border: OutlineInputBorder())),
        actions: [TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(ctx, controller.text.trim()), child: const Text('Save'))]));
    controller.dispose();
    return result;
  }

  Future<void> _laundryTransition(Map<String, dynamic> row) async {
    const stages = ['picked_up','washing','ironing','quality_check','ready','delivered','cancelled'];
    final current = row['status']?.toString() ?? 'received';
    final choices = stages.where((s) => s != current).toList();
    final target = await showDialog<String>(context: context, builder: (ctx) => AlertDialog(
      title: const Text('Update laundry stage'),
      content: Column(mainAxisSize: MainAxisSize.min, children: choices.map((s) =>
        ListTile(title: Text(s.replaceAll('_',' ')), onTap: () => Navigator.pop(ctx,s))).toList()),
      actions: [TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel'))]));
    if (target == null) return;
    final note = await _ask('Stage notes (optional)');
    await _run(() => _client.rpc('hotel_transition_laundry_order', params: {
      'p_order_id': row['id'], 'p_target_status': target, 'p_notes': note,
    }), 'Laundry order moved to $target');
  }

  Future<void> _linenMovement(Map<String, dynamic> item) async {
    final quantity = await _ask('Quantity to issue / receive');
    final parsed = double.tryParse(quantity ?? '');
    if (parsed == null || parsed <= 0) return;
    final kind = await showDialog<String>(context: context, builder: (ctx) => AlertDialog(
      title: const Text('Stock movement'),
      content: Column(mainAxisSize: MainAxisSize.min, children: [
        for (final s in ['purchase','issue','return','write_off'])
          ListTile(title: Text(s.replaceAll('_',' ')), onTap: () => Navigator.pop(ctx,s)),
      ]), actions: [TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel'))]));
    if (kind == null) return;
    String? roomId;
    if (kind == 'issue' || kind == 'return') {
      roomId = await showDialog<String>(context: context, builder: (ctx) => AlertDialog(
        title: const Text('Select room'), content: SizedBox(width: 360, child: ListView(shrinkWrap: true,
          children: _rooms.map((r) => ListTile(title: Text('Room ${r['room_number']}'),
            onTap: () => Navigator.pop(ctx, r['id'].toString()))).toList())),
        actions: [TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel'))]));
      if (roomId == null) return;
    }
    await _run(() => _client.rpc('hotel_record_linen_stock_movement', params: {
      'p_linen_item_id': item['id'], 'p_movement_type': kind,
      'p_quantity': parsed, 'p_room_id': roomId,
    }), 'Linen stock movement recorded');
  }

  Future<void> _minibarMovement(Map<String, dynamic> item) async {
    final quantity = await _ask('Quantity to replenish');
    final parsed = double.tryParse(quantity ?? '');
    if (parsed == null || parsed <= 0) return;
    final roomId = await showDialog<String>(context: context, builder: (ctx) => AlertDialog(
      title: const Text('Select room'), content: SizedBox(width: 360, child: ListView(shrinkWrap: true,
        children: _rooms.map((r) => ListTile(title: Text('Room ${r['room_number']}'),
          onTap: () => Navigator.pop(ctx, r['id'].toString()))).toList())),
      actions: [TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel'))]));
    if (roomId == null) return;
    await _run(() => _client.rpc('hotel_record_housekeeping_supply_movement', params: {
      'p_supply_id': item['id'], 'p_movement_type': 'issue',
      'p_quantity': parsed, 'p_room_id': roomId,
      'p_reference_type': 'minibar_replenishment',
    }), 'Room minibar replenished');
  }

  Future<void> _lostTransition(Map<String, dynamic> row) async {
    final status = row['status']?.toString() ?? 'found';
    final target = await showDialog<String>(context: context, builder: (ctx) => AlertDialog(
      title: const Text('Lost & found action'),
      content: Column(mainAxisSize: MainAxisSize.min, children: [
        for (final s in ['stored','claimed','returned','disposed'])
          ListTile(title: Text(s), onTap: () => Navigator.pop(ctx,s)),
      ]), actions: [TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel'))]));
    if (target == null || target == status) return;
    String? claimant; String? contact; String? notes;
    if (target == 'claimed' || target == 'returned') {
      claimant = await _ask('Verified claimant name');
      if (claimant == null || claimant.isEmpty) return;
      contact = await _ask('Verified claimant contact');
      if (contact == null || contact.isEmpty) return;
    } else if (target == 'disposed') {
      notes = await _ask('Disposal reason');
      if (notes == null || notes.isEmpty) return;
    }
    await _run(() => _client.rpc('hotel_transition_lost_found_item', params: {
      'p_item_id': row['id'], 'p_status': target,
      'p_claimant_name': claimant, 'p_claimant_contact': contact,
      'p_claim_notes': notes, 'p_claim_verified': target == 'claimed' || target == 'returned',
    }), 'Lost & found status updated');
  }

  Future<void> _convertRequest(Map<String, dynamic> row) async {
    await _run(() => _client.rpc('hotel_convert_maintenance_request', params: {
      'p_request_id': row['id'],
    }), 'Maintenance work order created');
  }

  Future<void> _assignTechnician(Map<String, dynamic> row) async {
    if (_staff.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('No active hotel staff profiles are available.')),
      );
      return;
    }
    final selected = await showDialog<Map<String, dynamic>>(context: context, builder: (ctx) => AlertDialog(
      title: const Text('Assign technician'),
      content: SizedBox(width: 360, child: ListView(shrinkWrap: true,
        children: _staff.map((person) => ListTile(
          title: Text(person['full_name']?.toString() ?? 'Staff'),
          onTap: () => Navigator.pop(ctx, person),
        )).toList())),
      actions: [TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel'))],
    ));
    if (selected == null) return;
    await _run(() => _client.rpc('hotel_assign_maintenance_technician', params: {
      'p_work_order_id': row['id'], 'p_staff_id': selected['id'],
      'p_assignment_role': 'technician',
    }), 'Technician assigned');
  }

  Future<void> _updateWorkOrder(Map<String, dynamic> row) async {
    final current = row['status']?.toString() ?? 'open';
    final target = current == 'open' ? 'in_progress' : current == 'in_progress' ? 'completed' : null;
    if (target == null) return;
    String? notes;
    if (target == 'completed') {
      notes = await _ask('Resolution notes (required)');
      if (notes == null || notes.isEmpty) return;
    }
    await _run(() => _client.rpc('hotel_update_maintenance_work_order', params: {
      'p_work_order_id': row['id'], 'p_status': target,
      'p_resolution_notes': notes,
    }), 'Work order updated');
  }

  Widget _section(String title, List<Map<String, dynamic>> rows, {
    required String Function(Map<String,dynamic>) heading,
    required String Function(Map<String,dynamic>) detail,
    Widget Function(Map<String,dynamic>)? action,
    String empty = 'No records found.',
  }) => rows.isEmpty
      ? Center(child: Padding(padding: const EdgeInsets.all(24), child: Text(empty)))
      : ListView.separated(padding: const EdgeInsets.all(12), itemCount: rows.length,
          separatorBuilder: (_, __) => const Divider(height: 1),
          itemBuilder: (ctx, i) { final row = rows[i]; return Card(child: ListTile(
            title: Text(heading(row)), subtitle: Text(detail(row)),
            trailing: action?.call(row) ?? const Icon(Icons.chevron_right),
          )); });

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Hotel Operations'),
      actions: [IconButton(onPressed: _busy ? null : _load, icon: const Icon(Icons.refresh))],
      bottom: TabBar(controller: _tabs, isScrollable: true, tabs: const [
        Tab(text: 'Laundry'), Tab(text: 'Linen & Minibar'),
        Tab(text: 'Lost & Found'), Tab(text: 'Maintenance'), Tab(text: 'Digital Check-in'),
      ])),
    body: _error != null ? Center(child: Padding(padding: const EdgeInsets.all(20), child: Text('Unable to load hotel operations: $_error')))
      : _busy && _laundry.isEmpty && _linen.isEmpty ? const Center(child: CircularProgressIndicator())
      : TabBarView(controller: _tabs, children: [
        _section('Laundry', _laundry, heading: (r) => _label(r,['order_number','guest_name','id']),
          detail: (r) => '${r['status'] ?? 'received'} · ${r['total_amount'] ?? r['total_paise'] ?? ''}',
          action: (r) => IconButton(tooltip: 'Advance stage', onPressed: _busy ? null : () => _laundryTransition(r), icon: const Icon(Icons.play_arrow))),
        ListView(padding: const EdgeInsets.all(12), children: [
          Text('Linen stock', style: Theme.of(context).textTheme.titleLarge),
          for (final r in _linen) Card(child: ListTile(title: Text(_label(r,['item_name','item_code'])),
            subtitle: Text('On hand: ${r['on_hand']} ${r['unit_name'] ?? 'piece'} · Reorder at ${r['reorder_level']}'),
            trailing: IconButton(onPressed: _busy ? null : () => _linenMovement(r), icon: const Icon(Icons.swap_vert)))),
          const Divider(), Text('Minibar / room amenities', style: Theme.of(context).textTheme.titleLarge),
          for (final r in _supplies) Card(child: ListTile(title: Text(_label(r,['name','item_name'])),
            subtitle: Text('On hand: ${r['on_hand'] ?? 0} · Reorder at ${r['reorder_level'] ?? 0}'),
            trailing: IconButton(onPressed: _busy ? null : () => _minibarMovement(r), icon: const Icon(Icons.add_shopping_cart)))),
        ]),
        _section('Lost & Found', _lost, heading: (r) => _label(r,['item_reference','item_name','description','id']),
          detail: (r) => '${r['status'] ?? 'found'} · ${r['storage_location'] ?? r['found_room_id'] ?? ''}',
          action: (r) => IconButton(onPressed: _busy ? null : () => _lostTransition(r), icon: const Icon(Icons.more_horiz))),
        ListView(padding: const EdgeInsets.all(12), children: [
          Text('Maintenance requests', style: Theme.of(context).textTheme.titleLarge),
          for (final r in _requests) Card(child: ListTile(title: Text(_label(r,['title','request_number'])),
            subtitle: Text('${r['status']} · ${r['priority']}'),
            trailing: r['status'] == 'submitted' || r['status'] == 'acknowledged'
              ? TextButton(onPressed: _busy ? null : () => _convertRequest(r), child: const Text('Create work order'))
              : const Icon(Icons.check))),
          const Divider(), Text('Work orders', style: Theme.of(context).textTheme.titleLarge),
          for (final r in _workOrders) Card(child: ListTile(title: Text(_label(r,['work_order_number','title'])),
            subtitle: Text('${r['status']} · ${r['priority']}'),
            trailing: Wrap(children: [
              if (r['status'] == 'open' || r['status'] == 'in_progress')
                IconButton(tooltip: 'Assign technician', onPressed: _busy ? null : () => _assignTechnician(r),
                  icon: const Icon(Icons.person_add_alt_1)),
              TextButton(onPressed: _busy ? null : () => _updateWorkOrder(r),
                child: Text(r['status'] == 'open' ? 'Start' : r['status'] == 'in_progress' ? 'Complete' : 'Closed')),
            ]))),
        ]),
        _section('Digital Check-in', _checkins, heading: (r) => _label(r,['full_legal_name','guest_id']),
          detail: (r) => '${r['status']} · ${r['created_at'] ?? ''}',
          empty: 'No digital check-in submissions are awaiting review.'),
      ]),
  );
}
