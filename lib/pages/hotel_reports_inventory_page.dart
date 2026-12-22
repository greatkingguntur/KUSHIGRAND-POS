// ignore_for_file: deprecated_member_use, use_build_context_synchronously

import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

/// Native reports and inventory workspace. Reads tenant-scoped hotel records;
/// stock purchases are recorded through the audited hotel stock RPC.
class HotelReportsInventoryPage extends StatefulWidget {
  const HotelReportsInventoryPage({super.key, required this.hotelId});
  final String hotelId;

  @override
  State<HotelReportsInventoryPage> createState() => _HotelReportsInventoryPageState();
}

class _HotelReportsInventoryPageState extends State<HotelReportsInventoryPage>
    with SingleTickerProviderStateMixin {
  final _db = Supabase.instance.client;
  late final TabController _tabs;
  DateTimeRange _range = DateTimeRange(
    start: DateTime(DateTime.now().year, DateTime.now().month, 1),
    end: DateTime.now(),
  );
  bool _busy = false;
  String? _error;
  List<Map<String, dynamic>> _reservations = [];
  List<Map<String, dynamic>> _linen = [];
  List<Map<String, dynamic>> _supplies = [];
  List<Map<String, dynamic>> _checkins = [];
  List<Map<String, dynamic>> _maintenance = [];
  List<Map<String, dynamic>> _syncLogs = [];
  List<Map<String, dynamic>> _notifications = [];

  @override
  void initState() {
    super.initState();
    _tabs = TabController(length: 3, vsync: this);
    _load();
  }

  @override
  void dispose() {
    _tabs.dispose();
    super.dispose();
  }

  String _day(DateTime value) =>
      '${value.year.toString().padLeft(4, '0')}-${value.month.toString().padLeft(2, '0')}-${value.day.toString().padLeft(2, '0')}';

  List<Map<String, dynamic>> _maps(dynamic value) =>
      (value as List).map((row) => Map<String, dynamic>.from(row as Map)).toList();

  Future<void> _load() async {
    if (_busy) return;
    setState(() { _busy = true; _error = null; });
    try {
      final values = await Future.wait([
        _db.from('hotel_reservations').select('*').eq('hotel_id', widget.hotelId)
          .gte('created_at', '${_day(_range.start)}T00:00:00')
          .lte('created_at', '${_day(_range.end)}T23:59:59')
          .order('created_at', ascending: false).limit(500),
        _db.from('hotel_linen_items').select('*').eq('hotel_id', widget.hotelId)
          .eq('is_active', true).order('item_name'),
        _db.from('hotel_housekeeping_supplies').select('*').eq('hotel_id', widget.hotelId)
          .eq('is_active', true).order('name'),
        _db.from('hotel_guest_checkin_submissions').select('*').eq('hotel_id', widget.hotelId)
          .order('created_at', ascending: false).limit(150),
        _db.from('hotel_maintenance_work_orders').select('*').eq('hotel_id', widget.hotelId)
          .order('created_at', ascending: false).limit(150),
        _db.from('integration_sync_logs').select('id,provider,event_type,status,message,created_at')
          .eq('hotel_id', widget.hotelId).order('created_at', ascending: false).limit(150),
        _db.from('hotel_channel_notifications').select('id,reservation_id,audience,notification_type,title,message,read_at,created_at')
          .eq('hotel_id', widget.hotelId).order('created_at', ascending: false).limit(150),
      ]);
      if (!mounted) return;
      setState(() {
        _reservations = _maps(values[0]); _linen = _maps(values[1]);
        _supplies = _maps(values[2]); _checkins = _maps(values[3]);
        _maintenance = _maps(values[4]); _syncLogs = _maps(values[5]);
        _notifications = _maps(values[6]);
      });
    } catch (e) {
      if (mounted) setState(() => _error = e.toString());
    } finally {
      if (mounted) {
        setState(() => _busy = false);
      }
    }
  }

  Future<void> _chooseRange() async {
    final picked = await showDateRangePicker(context: context,
      firstDate: DateTime(2020), lastDate: DateTime(2100), initialDateRange: _range);
    if (picked == null || !mounted) return;
    setState(() => _range = picked);
    await _load();
  }

  Future<void> _purchaseLinen(Map<String, dynamic> item) async {
    final controller = TextEditingController();
    final quantity = await showDialog<double>(context: context, builder: (ctx) => AlertDialog(
      title: Text('Purchase ${item['item_name'] ?? 'linen stock'}'),
      content: TextField(controller: controller, autofocus: true, keyboardType: const TextInputType.numberWithOptions(decimal: true),
        decoration: const InputDecoration(labelText: 'Quantity received', border: OutlineInputBorder())),
      actions: [
        TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
        FilledButton(onPressed: () => Navigator.pop(ctx, double.tryParse(controller.text.trim())),
          child: const Text('Record purchase')),
      ]));
    controller.dispose();
    if (quantity == null || quantity <= 0) return;
    setState(() => _busy = true);
    try {
      await _db.rpc('hotel_record_linen_stock_movement', params: {
        'p_linen_item_id': item['id'], 'p_movement_type': 'purchase',
        'p_quantity': quantity, 'p_room_id': null,
      });
      if (mounted) setState(() => _busy = false);
      await _load();
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Stock purchase recorded.')),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Purchase failed: $e')),
        );
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  int get _confirmed => _reservations.where((r) => ['confirmed','checked_in','checked_out'].contains(r['status'])).length;
  int get _cancelled => _reservations.where((r) => r['status'] == 'cancelled').length;
  int get _arrivals => _reservations.where((r) => (r['check_in_date']?.toString() ?? '').startsWith(_day(_range.start))).length;
  List<Map<String, dynamic>> get _lowLinen => _linen.where((r) =>
    (num.tryParse(r['on_hand']?.toString() ?? '') ?? 0) <=
    (num.tryParse(r['reorder_level']?.toString() ?? '') ?? 0)).toList();
  List<Map<String, dynamic>> get _lowSupplies => _supplies.where((r) =>
    (num.tryParse(r['on_hand']?.toString() ?? '') ?? 0) <=
    (num.tryParse(r['reorder_level']?.toString() ?? '') ?? 0)).toList();

  Widget _metric(String label, Object value, IconData icon) => Card(
    child: Padding(padding: const EdgeInsets.all(12), child: Row(children: [
      Icon(icon), const SizedBox(width: 10), Expanded(child: Column(
        crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(value.toString(), style: Theme.of(context).textTheme.titleLarge),
          Text(label, style: Theme.of(context).textTheme.bodySmall),
        ])),
    ])));

  Widget _section(String title, List<Widget> children) => Card(
    child: Padding(padding: const EdgeInsets.all(12), child: Column(
      crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text(title, style: Theme.of(context).textTheme.titleMedium),
        const SizedBox(height: 8), ...children,
      ])));

  Widget _inventoryTab() => ListView(padding: const EdgeInsets.all(12), children: [
    _section('Low-stock alerts', [
      if (_lowLinen.isEmpty && _lowSupplies.isEmpty)
        const ListTile(leading: Icon(Icons.check_circle_outline), title: Text('No low-stock items')),
      for (final row in _lowLinen)
        ListTile(leading: const Icon(Icons.warning_amber), title: Text(row['item_name'].toString()),
          subtitle: Text('Linen · On hand ${row['on_hand']} · Reorder at ${row['reorder_level']}'),
          trailing: IconButton(tooltip: 'Record purchase', onPressed: _busy ? null : () => _purchaseLinen(row),
            icon: const Icon(Icons.add_shopping_cart))),
      for (final row in _lowSupplies)
        ListTile(leading: const Icon(Icons.warning_amber), title: Text(row['name'].toString()),
          subtitle: Text('Room supplies · On hand ${row['on_hand']} · Reorder at ${row['reorder_level']}')),
    ]),
    _section('Linen inventory', [
      if (_linen.isEmpty) const ListTile(title: Text('No active linen items configured')),
      for (final row in _linen) ListTile(title: Text(row['item_name'].toString()),
        subtitle: Text('${row['on_hand']} ${row['unit_name'] ?? 'units'} · Reorder level ${row['reorder_level']}'),
        trailing: IconButton(tooltip: 'Record purchase', onPressed: _busy ? null : () => _purchaseLinen(row),
          icon: const Icon(Icons.add_shopping_cart))),
    ]),
    _section('Room supplies / minibar inventory', [
      if (_supplies.isEmpty) const ListTile(title: Text('No active room supplies configured')),
      for (final row in _supplies) ListTile(title: Text(row['name'].toString()),
        subtitle: Text('On hand ${row['on_hand'] ?? 0} · Reorder level ${row['reorder_level'] ?? 0}')),
    ]),
    _section('Purchasing and stock movement', [
      const ListTile(leading: Icon(Icons.receipt_long_outlined),
        title: Text('Linen purchases'), subtitle: Text('Purchases are posted through the audited hotel_record_linen_stock_movement workflow.')),
      const ListTile(leading: Icon(Icons.sync_alt), title: Text('Stock issues, returns and write-offs'),
        subtitle: Text('Use Hotel Operations → Linen & Minibar to record room issues, returns and write-offs.')),
    ]),
  ]);

  Widget _reportsTab() => ListView(padding: const EdgeInsets.all(12), children: [
    Card(child: ListTile(leading: const Icon(Icons.date_range), title: const Text('Report period'),
      subtitle: Text('${_day(_range.start)} to ${_day(_range.end)}'),
      trailing: TextButton(onPressed: _busy ? null : _chooseRange, child: const Text('Change')))),
    GridView.count(shrinkWrap: true, physics: const NeverScrollableScrollPhysics(),
      crossAxisCount: MediaQuery.sizeOf(context).width > 650 ? 3 : 2,
      childAspectRatio: 2.2, children: [
        _metric('Reservations created', _reservations.length, Icons.calendar_month),
        _metric('Confirmed / completed', _confirmed, Icons.check_circle_outline),
        _metric('Cancelled', _cancelled, Icons.event_busy),
        _metric('Arrivals on start date', _arrivals, Icons.login),
        _metric('Low-stock items', _lowLinen.length + _lowSupplies.length, Icons.inventory),
        _metric('Open maintenance work', _maintenance.where((r) => ['open','in_progress'].contains(r['status'])).length, Icons.handyman),
      ]),
    _section('Reservation summary', [
      for (final status in ['pending','confirmed','checked_in','checked_out','cancelled','no_show'])
        ListTile(dense: true, title: Text(status.replaceAll('_',' ')),
          trailing: Text(_reservations.where((r) => r['status'] == status).length.toString())),
    ]),
  ]);

  Widget _lifecycleTab() => ListView(padding: const EdgeInsets.all(12), children: [
    _section('Digital check-in lifecycle', [
      if (_checkins.isEmpty) const ListTile(title: Text('No digital check-in submissions')),
      for (final row in _checkins.take(60)) ListTile(
        leading: Icon(row['status'] == 'approved' ? Icons.verified : Icons.pending_actions),
        title: Text(row['full_legal_name']?.toString() ?? 'Guest check-in'),
        subtitle: Text('${row['status']} · ${row['created_at']}')),
    ]),
    _section('Maintenance lifecycle', [
      if (_maintenance.isEmpty) const ListTile(title: Text('No maintenance work orders')),
      for (final row in _maintenance.take(60)) ListTile(
        leading: const Icon(Icons.handyman_outlined),
        title: Text(row['work_order_number']?.toString() ?? row['title']?.toString() ?? 'Work order'),
        subtitle: Text('${row['status']} · ${row['priority']} · ${row['created_at']}')),
    ]),
    _section('Integration and audit events', [
      if (_syncLogs.isEmpty) const ListTile(title: Text('No integration events recorded')),
      for (final row in _syncLogs.take(80)) ListTile(
        leading: Icon(row['status'] == 'success' ? Icons.check_circle_outline : Icons.warning_amber),
        title: Text('${row['provider']} · ${row['event_type']}'),
        subtitle: Text('${row['status']} · ${row['message']} · ${row['created_at']}')),
    ]),
    _section('Notification history', [
      if (_notifications.isEmpty) const ListTile(title: Text('No channel notifications recorded')),
      for (final row in _notifications.take(80)) ListTile(
        leading: Icon(row['read_at'] == null ? Icons.mark_email_unread_outlined : Icons.mark_email_read_outlined),
        title: Text(row['title']?.toString() ?? row['notification_type']?.toString() ?? 'Notification'),
        subtitle: Text('${row['audience']} · ${row['created_at']}')),
    ]),
  ]);

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Hotel Reports & Inventory'),
      actions: [IconButton(onPressed: _busy ? null : _load, tooltip: 'Refresh', icon: const Icon(Icons.refresh))],
      bottom: TabBar(controller: _tabs, isScrollable: true, tabs: const [
        Tab(text: 'Reports'), Tab(text: 'Inventory'), Tab(text: 'Lifecycle & Alerts'),
      ])),
    body: Column(children: [
      if (_busy) const LinearProgressIndicator(),
      if (_error != null) MaterialBanner(content: Text(_error!),
        leading: const Icon(Icons.error_outline), actions: [
          TextButton(onPressed: _load, child: const Text('Retry')),
        ]),
      Expanded(child: TabBarView(controller: _tabs, children: [
        _reportsTab(), _inventoryTab(), _lifecycleTab(),
      ])),
    ]),
  );
}
