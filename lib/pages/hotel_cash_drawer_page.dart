import 'dart:math';

import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart' as sb;

/// Native Android interface for the canonical hospitality cash-drawer ledger.
/// All mutations are performed by role-checked server RPCs.
class HotelCashDrawerPage extends StatefulWidget {
  const HotelCashDrawerPage({super.key, required this.restaurantId});
  final String restaurantId;

  @override
  State<HotelCashDrawerPage> createState() => _HotelCashDrawerPageState();
}

class _HotelCashDrawerPageState extends State<HotelCashDrawerPage> {
  final _client = sb.Supabase.instance.client;
  final _drawerName = TextEditingController(text: 'Main cash drawer');
  final _opening = TextEditingController(text: '0.00');
  final _actual = TextEditingController();
  final _closingNote = TextEditingController();
  Map<String, dynamic>? _session;
  List<Map<String, dynamic>> _history = [];
  List<Map<String, dynamic>> _movements = [];
  Map<String, dynamic>? _report;
  bool _loading = true;
  bool _busy = false;
  String? _error;

  String _uuid() {
    final random = Random.secure();
    final bytes = List<int>.generate(16, (_) => random.nextInt(256));
    bytes[6] = (bytes[6] & 15) | 64;
    bytes[8] = (bytes[8] & 63) | 128;
    final hex = bytes.map((v) => v.toRadixString(16).padLeft(2, '0')).join();
    return '${hex.substring(0, 8)}-${hex.substring(8, 12)}-${hex.substring(12, 16)}-${hex.substring(16, 20)}-${hex.substring(20)}';
  }

  int _paise(String value, {bool allowZero = false}) {
    final amount = double.tryParse(value.trim());
    if (amount == null || !amount.isFinite || amount < 0 || (!allowZero && amount == 0)) {
      throw const FormatException('Enter a valid amount in rupees.');
    }
    return (amount * 100).round();
  }

  String _money(Object? value) =>
      '₹${(((value as num?)?.toInt() ?? 0) / 100).toStringAsFixed(2)}';

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _drawerName.dispose();
    _opening.dispose();
    _actual.dispose();
    _closingNote.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    if (mounted) setState(() { _loading = true; _error = null; });
    try {
      final rows = await _client.from('hospitality_cash_drawer_sessions')
          .select('*').eq('restaurant_id', widget.restaurantId)
          .order('opened_at', ascending: false).limit(20);
      final sessions = List<Map<String, dynamic>>.from(rows);
      final open = sessions.where((row) => row['status'] == 'open');
      final active = open.isEmpty ? null : open.first;
      List<Map<String, dynamic>> moves = [];
      if (active != null) {
        final raw = await _client.from('hospitality_cash_drawer_movements')
            .select('*').eq('restaurant_id', widget.restaurantId)
            .eq('session_id', active['id']).order('created_at');
        moves = List<Map<String, dynamic>>.from(raw);
      }
      final now = DateTime.now();
      final report = await _client.rpc('get_hospitality_financial_report', params: {
        'p_restaurant_id': widget.restaurantId,
        'p_from': DateTime(now.year, now.month, now.day).toUtc().toIso8601String(),
        'p_to': DateTime(now.year, now.month, now.day).add(const Duration(days: 1)).toUtc().toIso8601String(),
      });
      if (!mounted) return;
      setState(() {
        _history = sessions;
        _session = active;
        _movements = moves;
        _report = Map<String, dynamic>.from(report as Map);
      });
    } catch (error) {
      if (mounted) setState(() => _error = error.toString());
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _run(Future<void> Function() action) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await action();
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Cash drawer updated.')),
        );
      }
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Not saved: $error')),
        );
      }
    } finally {
      if (mounted) {
        setState(() => _busy = false);
        await _load();
      }
    }
  }

  Future<void> _openDrawer() async {
    await _run(() async {
      await _client.rpc('open_hospitality_cash_drawer', params: {
        'p_restaurant_id': widget.restaurantId,
        'p_drawer_name': _drawerName.text.trim(),
        'p_opening_float_paise': _paise(_opening.text, allowZero: true),
      });
    });
  }

  Future<void> _movement(String type) async {
    final amount = TextEditingController();
    final reason = TextEditingController();
    final reference = TextEditingController();
    final accepted = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(type == 'cash_in' ? 'Cash in' : 'Cash out'),
        content: SingleChildScrollView(child: Column(mainAxisSize: MainAxisSize.min, children: [
          TextField(controller: amount, keyboardType: const TextInputType.numberWithOptions(decimal: true),
              decoration: const InputDecoration(labelText: 'Amount ₹')),
          TextField(controller: reason, decoration: const InputDecoration(labelText: 'Reason (required)')),
          TextField(controller: reference, decoration: const InputDecoration(labelText: 'Reference (optional)')),
        ])),
        actions: [
          TextButton(onPressed: () => Navigator.pop(dialogContext, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(dialogContext, true), child: const Text('Save movement')),
        ],
      ),
    );
    if (accepted != true || !mounted) {
      amount.dispose(); reason.dispose(); reference.dispose();
      return;
    }
    try {
      final paise = _paise(amount.text);
      final note = reason.text.trim();
      if (note.length < 3) throw const FormatException('Enter a reason of at least 3 characters.');
      await _run(() async {
        await _client.rpc('record_hospitality_cash_drawer_movement', params: {
          'p_restaurant_id': widget.restaurantId,
          'p_session_id': _session!['id'],
          'p_movement_type': type,
          'p_amount_paise': paise,
          'p_reason': note,
          'p_idempotency_key': _uuid(),
          'p_reference': reference.text.trim(),
        });
      });
    } catch (error) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Not saved: $error')));
    } finally {
      amount.dispose(); reason.dispose(); reference.dispose();
    }
  }

  Future<void> _closeDrawer() async {
    final actual = TextEditingController();
    final note = TextEditingController();
    final accepted = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Close and reconcile drawer'),
        content: Column(mainAxisSize: MainAxisSize.min, children: [
          Text('Expected cash is calculated from the canonical folio payment and refund ledgers plus drawer movements.'),
          TextField(controller: actual, keyboardType: const TextInputType.numberWithOptions(decimal: true),
              decoration: const InputDecoration(labelText: 'Actual counted cash ₹')),
          TextField(controller: note, decoration: const InputDecoration(labelText: 'Closing note (optional)')),
        ]),
        actions: [
          TextButton(onPressed: () => Navigator.pop(dialogContext, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(dialogContext, true), child: const Text('Close drawer')),
        ],
      ),
    );
    if (accepted == true && mounted) {
      try {
        await _run(() async {
          final result = await _client.rpc('close_hospitality_cash_drawer', params: {
            'p_restaurant_id': widget.restaurantId,
            'p_session_id': _session!['id'],
            'p_actual_cash_paise': _paise(actual.text, allowZero: true),
            'p_closing_note': note.text.trim(),
          });
          if (mounted) {
            final data = Map<String, dynamic>.from(result as Map);
            ScaffoldMessenger.of(context).showSnackBar(SnackBar(
              content: Text('Expected ${_money(data['expected_cash_paise'])} · variance ${_money(data['variance_paise'])}'),
            ));
          }
        });
      } catch (error) {
        if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Close failed: $error')));
      }
    }
    actual.dispose();
    note.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final session = _session;
    return Scaffold(
      appBar: AppBar(title: const Text('Cash Drawer & Reconciliation'),
          actions: [IconButton(onPressed: _load, icon: const Icon(Icons.refresh))]),
      body: _loading ? const Center(child: CircularProgressIndicator())
          : _error != null ? Center(child: Padding(padding: const EdgeInsets.all(20),
              child: Text('Unable to load cash drawer: $_error')))
          : RefreshIndicator(onRefresh: _load, child: ListView(padding: const EdgeInsets.all(16), children: [
              if (_report != null) Card(child: Padding(padding: const EdgeInsets.all(16), child: Column(
                crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text('Today’s financial summary', style: Theme.of(context).textTheme.titleMedium),
                  const SizedBox(height: 8),
                  _metric('Collections', _money(_report!['gross_collections_paise'])),
                  _metric('Cash collections', _money(_report!['cash_collections_paise'])),
                  _metric('Refunds', _money(_report!['refunds_paise'])),
                  _metric('Net collections', _money(_report!['net_collections_paise'])),
                ],
              ))),
              if (session == null) Card(child: Padding(padding: const EdgeInsets.all(16), child: Column(
                crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text('Open a cash drawer', style: Theme.of(context).textTheme.titleMedium),
                  TextField(controller: _drawerName, decoration: const InputDecoration(labelText: 'Drawer name')),
                  TextField(controller: _opening, keyboardType: const TextInputType.numberWithOptions(decimal: true),
                      decoration: const InputDecoration(labelText: 'Opening float ₹')),
                  const SizedBox(height: 12),
                  FilledButton.icon(onPressed: _busy ? null : _openDrawer,
                      icon: const Icon(Icons.lock_open), label: const Text('Open drawer')),
                ],
              ))) else ...[
                Card(child: Padding(padding: const EdgeInsets.all(16), child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Text(session['drawer_name']?.toString() ?? 'Cash drawer',
                        style: Theme.of(context).textTheme.titleMedium),
                    Text('Opened ${session['opened_at']}'),
                    _metric('Opening float', _money(session['opening_float_paise'])),
                    _metric('Cash in', _money(_movements.where((m) => m['movement_type'] == 'cash_in')
                        .fold<int>(0, (sum, m) => sum + ((m['amount_paise'] as num).toInt())))),
                    _metric('Cash out', _money(_movements.where((m) => m['movement_type'] == 'cash_out')
                        .fold<int>(0, (sum, m) => sum + ((m['amount_paise'] as num).toInt())))),
                    Wrap(spacing: 8, runSpacing: 8, children: [
                      OutlinedButton.icon(onPressed: _busy ? null : () => _movement('cash_in'),
                          icon: const Icon(Icons.add), label: const Text('Cash in')),
                      OutlinedButton.icon(onPressed: _busy ? null : () => _movement('cash_out'),
                          icon: const Icon(Icons.remove), label: const Text('Cash out')),
                      FilledButton.icon(onPressed: _busy ? null : _closeDrawer,
                          icon: const Icon(Icons.lock), label: const Text('Close & reconcile')),
                    ]),
                  ],
                ))),
                Card(child: Column(children: [
                  const ListTile(title: Text('Drawer movements')),
                  if (_movements.isEmpty) const ListTile(title: Text('No cash movements recorded yet.')),
                  for (final move in _movements) ListTile(
                    leading: Icon(move['movement_type'] == 'cash_in' ? Icons.south_west : Icons.north_east),
                    title: Text(move['reason'].toString()),
                    subtitle: Text('${move['movement_type']} · ${move['created_at']}'),
                    trailing: Text(_money(move['amount_paise'])),
                  ),
                ])),
              ],
              Card(child: Column(children: [
                const ListTile(title: Text('Recent drawer sessions')),
                if (_history.isEmpty) const ListTile(title: Text('No drawer sessions yet.')),
                for (final row in _history) ListTile(
                  leading: Icon(row['status'] == 'open' ? Icons.lock_open : Icons.lock),
                  title: Text(row['drawer_name'].toString()),
                  subtitle: Text('${row['status']} · ${row['opened_at']}'),
                  trailing: Text(row['status'] == 'closed'
                      ? 'Variance ${_money(row['variance_paise'])}' : 'Open'),
                ),
              ])),
              if (_busy) const LinearProgressIndicator(),
            ])),
    );
  }

  Widget _metric(String label, String value) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 4),
    child: Row(children: [Expanded(child: Text(label)), Text(value, style: const TextStyle(fontWeight: FontWeight.w700))]),
  );
}
