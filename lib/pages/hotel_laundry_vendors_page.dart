// ignore_for_file: use_build_context_synchronously, deprecated_member_use, sort_child_properties_last, curly_braces_in_flow_control_structures

import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

/// Native Android vendor directory, linen dispatch and return reconciliation.
/// Stock changes are performed only by tenant-checked database RPCs.
class HotelLaundryVendorsPage extends StatefulWidget {
  const HotelLaundryVendorsPage({super.key, required this.hotelId});
  final String hotelId;

  @override
  State<HotelLaundryVendorsPage> createState() => _HotelLaundryVendorsPageState();
}

class _HotelLaundryVendorsPageState extends State<HotelLaundryVendorsPage> {
  final _db = Supabase.instance.client;
  bool _loading = true;
  bool _saving = false;
  String? _error;
  List<Map<String, dynamic>> _vendors = [];
  List<Map<String, dynamic>> _linen = [];
  List<Map<String, dynamic>> _batches = [];
  List<Map<String, dynamic>> _batchItems = [];

  @override
  void initState() {
    super.initState();
    _load();
  }

  List<Map<String, dynamic>> _maps(dynamic value) => (value as List)
      .map((row) => Map<String, dynamic>.from(row as Map))
      .toList();

  Future<void> _load() async {
    setState(() { _loading = true; _error = null; });
    try {
      final values = await Future.wait([
        _db.from('hotel_laundry_vendors').select('*')
            .eq('hotel_id', widget.hotelId).order('vendor_name'),
        _db.from('hotel_linen_items').select('*')
            .eq('hotel_id', widget.hotelId).eq('is_active', true).order('item_name'),
        _db.from('hotel_laundry_vendor_batches').select('*')
            .eq('hotel_id', widget.hotelId).order('sent_at', ascending: false).limit(100),
        _db.from('hotel_laundry_vendor_batch_items').select('*')
            .eq('hotel_id', widget.hotelId).order('created_at'),
      ]);
      if (!mounted) return;
      setState(() {
        _vendors = _maps(values[0]);
        _linen = _maps(values[1]);
        _batches = _maps(values[2]);
        _batchItems = _maps(values[3]);
      });
    } catch (e) {
      if (mounted) setState(() => _error = e.toString());
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  void _message(String value) {
    if (mounted) ScaffoldMessenger.of(context)
        .showSnackBar(SnackBar(content: Text(value)));
  }

  Future<void> _perform(Future<void> Function() action, String success) async {
    if (_saving) return;
    setState(() => _saving = true);
    try {
      await action();
      await _load();
      _message(success);
    } catch (e) {
      _message('Operation failed: $e');
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _addVendor() async {
    final name = TextEditingController();
    final contact = TextEditingController();
    final phone = TextEditingController();
    final email = TextEditingController();
    final address = TextEditingController();
    final notes = TextEditingController();
    final formKey = GlobalKey<FormState>();
    final save = await showDialog<bool>(context: context, builder: (ctx) =>
      AlertDialog(
        title: const Text('Add laundry vendor'),
        content: SizedBox(width: 440, child: Form(key: formKey,
          child: SingleChildScrollView(child: Column(mainAxisSize: MainAxisSize.min,
            children: [
              TextFormField(controller: name, decoration: const InputDecoration(labelText: 'Vendor name *'),
                validator: (v) => v == null || v.trim().isEmpty ? 'Vendor name is required' : null),
              TextField(controller: contact, decoration: const InputDecoration(labelText: 'Contact person')),
              TextField(controller: phone, keyboardType: TextInputType.phone,
                decoration: const InputDecoration(labelText: 'Phone')),
              TextField(controller: email, keyboardType: TextInputType.emailAddress,
                decoration: const InputDecoration(labelText: 'Email')),
              TextField(controller: address, decoration: const InputDecoration(labelText: 'Address')),
              TextField(controller: notes, decoration: const InputDecoration(labelText: 'Notes')),
            ])))),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
          FilledButton(onPressed: () {
            if (formKey.currentState?.validate() ?? false) Navigator.pop(ctx, true);
          }, child: const Text('Save vendor')),
        ],
      ));
    if (save == true) {
      await _perform(() async {
        await _db.from('hotel_laundry_vendors').insert({
          'hotel_id': widget.hotelId,
          'vendor_name': name.text.trim(),
          'contact_name': contact.text.trim().isEmpty ? null : contact.text.trim(),
          'phone': phone.text.trim().isEmpty ? null : phone.text.trim(),
          'email': email.text.trim().isEmpty ? null : email.text.trim(),
          'address': address.text.trim().isEmpty ? null : address.text.trim(),
          'notes': notes.text.trim().isEmpty ? null : notes.text.trim(),
        });
      }, 'Laundry vendor saved');
    }
    name.dispose(); contact.dispose(); phone.dispose(); email.dispose();
    address.dispose(); notes.dispose();
  }

  Future<void> _toggleVendor(Map<String, dynamic> vendor) async {
    final active = vendor['is_active'] == true;
    await _perform(() async {
      await _db.from('hotel_laundry_vendors')
          .update({'is_active': !active})
          .eq('hotel_id', widget.hotelId).eq('id', vendor['id']);
    }, active ? 'Vendor deactivated' : 'Vendor activated');
  }

  Future<void> _dispatchBatch() async {
    final vendors = _vendors.where((v) => v['is_active'] == true).toList();
    if (vendors.isEmpty || _linen.isEmpty) {
      _message('Add an active vendor and linen catalogue items before dispatch.');
      return;
    }
    String vendorId = vendors.first['id'].toString();
    final batchNo = TextEditingController(
      text: 'LB-${DateTime.now().millisecondsSinceEpoch}');
    final notes = TextEditingController();
    DateTime? expected;
    final selected = <String>{};
    final quantities = <String, TextEditingController>{};
    for (final item in _linen) {
      quantities[item['id'].toString()] = TextEditingController(text: '1');
    }
    final ok = await showDialog<bool>(context: context, builder: (ctx) =>
      StatefulBuilder(builder: (ctx, setDialog) => AlertDialog(
        title: const Text('Dispatch linen to vendor'),
        content: SizedBox(width: 500, child: SingleChildScrollView(child: Column(
          mainAxisSize: MainAxisSize.min, children: [
            DropdownButtonFormField<String>(
              initialValue: vendorId,
              decoration: const InputDecoration(labelText: 'Vendor'),
              items: vendors.map((v) => DropdownMenuItem(
                value: v['id'].toString(), child: Text(v['vendor_name'].toString()))).toList(),
              onChanged: (v) => setDialog(() => vendorId = v!),
            ),
            TextField(controller: batchNo, decoration: const InputDecoration(labelText: 'Batch number *')),
            ListTile(contentPadding: EdgeInsets.zero,
              title: const Text('Expected return'),
              subtitle: Text(expected?.toLocal().toString() ?? 'Not specified'),
              trailing: const Icon(Icons.calendar_month),
              onTap: () async {
                final date = await showDatePicker(context: ctx,
                  initialDate: expected ?? DateTime.now().add(const Duration(days: 2)),
                  firstDate: DateTime.now(), lastDate: DateTime.now().add(const Duration(days: 365)));
                if (date != null && ctx.mounted) {
                  final time = await showTimePicker(context: ctx,
                    initialTime: TimeOfDay.fromDateTime(expected ?? date));
                  if (time != null) setDialog(() => expected =
                    DateTime(date.year, date.month, date.day, time.hour, time.minute));
                }
              }),
            const Divider(),
            const Align(alignment: Alignment.centerLeft,
              child: Text('Select linen items and quantities')),
            for (final item in _linen)
              CheckboxListTile(
                contentPadding: EdgeInsets.zero,
                value: selected.contains(item['id'].toString()),
                title: Text(item['item_name'].toString()),
                subtitle: Text('Available: ${item['on_hand']} ${item['unit_name'] ?? 'piece'}'),
                onChanged: (v) => setDialog(() {
                  if (v == true) { selected.add(item['id'].toString()); }
                  else { selected.remove(item['id'].toString()); }
                }),
                secondary: SizedBox(width: 82, child: TextField(
                  controller: quantities[item['id'].toString()],
                  keyboardType: const TextInputType.numberWithOptions(decimal: true),
                  decoration: const InputDecoration(labelText: 'Qty'),
                )),
              ),
            TextField(controller: notes, decoration: const InputDecoration(labelText: 'Dispatch notes')),
          ]))),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Dispatch')),
        ],
      )));
    if (ok == true) {
      if (batchNo.text.trim().isEmpty || selected.isEmpty) {
        _message('Enter a batch number and select at least one linen item.');
      } else {
        final payload = selected.map((id) => {
          'linen_item_id': id,
          'quantity_sent': double.tryParse(quantities[id]!.text.trim()) ?? 0,
        }).toList();
        await _perform(() async {
          await _db.rpc('hotel_create_linen_vendor_batch', params: {
            'p_vendor_id': vendorId,
            'p_batch_number': batchNo.text.trim(),
            'p_expected_return_at': expected?.toUtc().toIso8601String(),
            'p_notes': notes.text.trim().isEmpty ? null : notes.text.trim(),
            'p_items': payload,
          });
        }, 'Linen batch dispatched; stock ledger updated');
      }
    }
    batchNo.dispose(); notes.dispose();
    for (final controller in quantities.values) { controller.dispose(); }
  }

  Future<void> _reconcile(Map<String, dynamic> batch) async {
    final lines = _batchItems.where((x) => x['batch_id'] == batch['id']).toList();
    if (lines.isEmpty) { _message('This batch has no item lines to reconcile.'); return; }
    final returned = <String, TextEditingController>{};
    final damaged = <String, TextEditingController>{};
    for (final line in lines) {
      final id = line['linen_item_id'].toString();
      returned[id] = TextEditingController(text: (line['quantity_returned'] ?? 0).toString());
      damaged[id] = TextEditingController(text: (line['quantity_damaged'] ?? 0).toString());
    }
    final notes = TextEditingController();
    final ok = await showDialog<bool>(context: context, builder: (ctx) =>
      AlertDialog(
        title: Text('Reconcile batch ${batch['batch_number']}'),
        content: SizedBox(width: 520, child: SingleChildScrollView(child: Column(
          mainAxisSize: MainAxisSize.min, children: [
            const Text('Enter cumulative totals. Returned + damaged cannot exceed sent.'),
            for (final line in lines) ...[
              const Divider(),
              Align(alignment: Alignment.centerLeft,
                child: Text(_linenName(line['linen_item_id'].toString()),
                  style: Theme.of(context).textTheme.titleSmall)),
              Text('Sent: ${line['quantity_sent']}'),
              Row(children: [
                Expanded(child: TextField(controller: returned[line['linen_item_id'].toString()],
                  keyboardType: const TextInputType.numberWithOptions(decimal: true),
                  decoration: const InputDecoration(labelText: 'Total returned'))),
                const SizedBox(width: 12),
                Expanded(child: TextField(controller: damaged[line['linen_item_id'].toString()],
                  keyboardType: const TextInputType.numberWithOptions(decimal: true),
                  decoration: const InputDecoration(labelText: 'Total damaged / missing'))),
              ]),
            ],
            TextField(controller: notes, decoration: const InputDecoration(labelText: 'Reconciliation notes')),
          ]))),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Save reconciliation')),
        ],
      ));
    if (ok == true) {
      final payload = lines.map((line) {
        final id = line['linen_item_id'].toString();
        return {
          'linen_item_id': id,
          'quantity_returned': double.tryParse(returned[id]!.text.trim()) ?? -1,
          'quantity_damaged': double.tryParse(damaged[id]!.text.trim()) ?? -1,
        };
      }).toList();
      await _perform(() async {
        await _db.rpc('hotel_reconcile_linen_vendor_batch', params: {
          'p_batch_id': batch['id'], 'p_items': payload,
          'p_notes': notes.text.trim().isEmpty ? null : notes.text.trim(),
        });
      }, 'Vendor batch reconciliation saved');
    }
    for (final controller in returned.values) { controller.dispose(); }
    for (final controller in damaged.values) { controller.dispose(); }
    notes.dispose();
  }

  String _linenName(String id) {
    final row = _linen.where((x) => x['id'].toString() == id).firstOrNull;
    return row?['item_name']?.toString() ?? 'Linen item';
  }

  String _vendorName(String id) {
    final row = _vendors.where((x) => x['id'].toString() == id).firstOrNull;
    return row?['vendor_name']?.toString() ?? 'Vendor';
  }

  Widget _vendorList() => Column(children: [
    Align(alignment: Alignment.centerRight, child: FilledButton.icon(
      onPressed: _saving ? null : _addVendor,
      icon: const Icon(Icons.add), label: const Text('Add vendor'))),
    if (_vendors.isEmpty) const Padding(padding: EdgeInsets.all(24),
      child: Text('No laundry vendors configured.')),
    for (final vendor in _vendors)
      Card(child: ListTile(
        leading: const Icon(Icons.local_laundry_service_outlined),
        title: Text(vendor['vendor_name']?.toString() ?? 'Vendor'),
        subtitle: Text([
          vendor['contact_name'], vendor['phone'], vendor['email'],
          vendor['is_active'] == true ? 'Active' : 'Inactive',
        ].where((x) => x != null && x.toString().isNotEmpty).join(' · ')),
        trailing: IconButton(
          tooltip: vendor['is_active'] == true ? 'Deactivate vendor' : 'Activate vendor',
          onPressed: _saving ? null : () => _toggleVendor(vendor),
          icon: Icon(vendor['is_active'] == true ? Icons.pause_circle_outline : Icons.play_circle_outline)),
      )),
  ]);

  Widget _batchList() => Column(children: [
    Align(alignment: Alignment.centerRight, child: FilledButton.icon(
      onPressed: _saving ? null : _dispatchBatch,
      icon: const Icon(Icons.outbox_outlined), label: const Text('Dispatch linen'))),
    if (_batches.isEmpty) const Padding(padding: EdgeInsets.all(24),
      child: Text('No vendor batches yet.')),
    for (final batch in _batches)
      Card(child: ListTile(
        leading: const Icon(Icons.inventory_2_outlined),
        title: Text(batch['batch_number']?.toString() ?? 'Batch'),
        subtitle: Text('${_vendorName(batch['vendor_id'].toString())} · ${batch['status']} · Sent ${batch['sent_at'] ?? ''}'),
        isThreeLine: true,
        trailing: batch['status'] == 'sent' || batch['status'] == 'in_progress'
          ? IconButton(tooltip: 'Reconcile returned and damaged linen',
              onPressed: _saving ? null : () => _reconcile(batch),
              icon: const Icon(Icons.fact_check_outlined))
          : const Icon(Icons.verified_outlined),
      )),
  ]);

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Laundry Vendors & Linen Dispatch'),
      actions: [IconButton(onPressed: _loading ? null : _load,
        icon: const Icon(Icons.refresh))]),
    body: _loading ? const Center(child: CircularProgressIndicator())
      : _error != null ? Center(child: Padding(padding: const EdgeInsets.all(20),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            Text('Unable to load vendor operations: $_error'),
            FilledButton(onPressed: _load, child: const Text('Retry')),
          ])))
      : RefreshIndicator(onRefresh: _load, child: ListView(padding: const EdgeInsets.all(12),
          children: [
            Card(child: Padding(padding: const EdgeInsets.all(12), child: Column(
              crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text('Vendor directory', style: Theme.of(context).textTheme.titleLarge),
                const SizedBox(height: 8), _vendorList(),
              ]))),
            Card(child: Padding(padding: const EdgeInsets.all(12), child: Column(
              crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text('Vendor batches', style: Theme.of(context).textTheme.titleLarge),
                const SizedBox(height: 8), _batchList(),
              ]))),
          ])),
  );
}
