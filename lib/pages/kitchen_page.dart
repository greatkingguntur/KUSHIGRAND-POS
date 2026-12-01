import 'dart:async';

// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:printing/printing.dart';

import '../data/app_database.dart';
import '../data/auth_repository.dart';
import '../data/order_repository.dart';
import '../services/receipt_service.dart';
import '../services/thermal_print_service.dart';

class KitchenPage extends StatefulWidget {
  const KitchenPage({super.key, required this.actor});
  final AuthSession actor;

  @override
  State<KitchenPage> createState() => _KitchenPageState();
}

class _KitchenPageState extends State<KitchenPage> {
  final repository = OrderRepository(AppDatabase.instance);
  final receiptService = ReceiptService();
  final thermalPrintService = ThermalPrintService();
  List<Map<String, Object?>> tickets = [];
  final Map<String, List<Map<String, Object?>>> items = {};
  bool loading = true;
  String? error;
  Timer? _refreshTimer;
  bool _refreshInProgress = false;
  String? _stationId;
  List<Map<String, Object?>> _stations = [];
  final Set<String> updating = {};

  @override
  void initState() {
    super.initState();
    _loadStations();
    refresh();
    _refreshTimer = Timer.periodic(const Duration(seconds: 5), (_) {
      if (mounted && !_refreshInProgress) refresh(showLoading: false);
    });
  }

  Future<void> _loadStations() async {
    try {
      final rows = await repository.getKitchenStations();
      if (mounted) setState(() => _stations = rows);
    } catch (_) {
      // The ticket list remains usable if station metadata cannot be loaded.
    }
  }

  Future<void> refresh({bool showLoading = true}) async {
    if (_refreshInProgress) return;
    _refreshInProgress = true;
    if (showLoading && mounted) setState(() { loading = true; error = null; });
    try {
      final rows = await repository.getKitchenTickets(stationId: _stationId);
      final loadedItems = <String, List<Map<String, Object?>>>{};
      for (final ticket in rows) {
        final id = ticket['id'] as String;
        loadedItems[id] = await repository.getKitchenTicketItems(id);
      }
      if (!mounted) return;
      setState(() { tickets = rows; items
        ..clear()
        ..addAll(loadedItems); loading = false; });
    } catch (e) {
      if (!mounted) return;
      setState(() { error = e.toString(); loading = false; });
    } finally {
      _refreshInProgress = false;
    }
  }

  @override
  void dispose() {
    _refreshTimer?.cancel();
    super.dispose();
  }

  String _nextStatus(String status) => switch (status) {
    'queued' => 'preparing',
    'preparing' => 'ready',
    'ready' => 'served',
    _ => status,
  };

  String _actionLabel(String status) => switch (status) {
    'queued' => 'Start preparing',
    'preparing' => 'Mark ready',
    'ready' => 'Mark served',
    _ => 'Completed',
  };


  Future<void> _printThermalTicket(
    Map<String, Object?> ticket,
    List<Map<String, Object?>> ticketItems,
  ) async {
    final messenger = ScaffoldMessenger.of(context);
    try {
      final settings = await thermalPrintService.readSettings();
      final paperWidth = int.tryParse(settings['paperWidth'] ?? '') ?? 80;
      final bytes = await thermalPrintService.buildKot(
        ticket: ticket,
        items: ticketItems,
        paperWidthMm: paperWidth,
      );
      await thermalPrintService.printConfigured(bytes);
      if (mounted) {
        messenger.showSnackBar(
          const SnackBar(content: Text('Kitchen ticket data sent to the configured thermal printer.')),
        );
      }
    } catch (e) {
      if (mounted) {
        messenger.showSnackBar(
          SnackBar(content: Text('Thermal kitchen ticket failed: $e')),
        );
      }
    }
  }

  Future<void> _printTicket(
    Map<String, Object?> ticket,
    List<Map<String, Object?>> ticketItems,
  ) async {
    final paperWidth = await showDialog<double>(
      context: context,
      builder: (dialogContext) => SimpleDialog(
        title: const Text('Select thermal paper size'),
        children: [
          SimpleDialogOption(
            onPressed: () => Navigator.pop(dialogContext, 58.0),
            child: const Text('58mm printer'),
          ),
          SimpleDialogOption(
            onPressed: () => Navigator.pop(dialogContext, 80.0),
            child: const Text('80mm printer'),
          ),
        ],
      ),
    );
    if (paperWidth == null || !mounted) return;
    final messenger = ScaffoldMessenger.of(context);
    try {
      final bytes = await receiptService.buildKotPdf(
        ticket: ticket,
        items: ticketItems,
        paperWidthMm: paperWidth,
      );
      await Printing.layoutPdf(
        name: 'KOT-${ticket['ticket_number'] ?? 'ticket'}',
        onLayout: (_) async => bytes,
      );
    } catch (e) {
      if (mounted) {
        messenger.showSnackBar(
          SnackBar(content: Text('Could not print kitchen ticket: $e')),
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    if (loading) return const Center(child: CircularProgressIndicator());
    if (error != null) {
      return Center(child: Padding(
      padding: const EdgeInsets.all(24),
      child: Column(mainAxisSize: MainAxisSize.min, children: [
        Text(error!), const SizedBox(height: 12),
        OutlinedButton(onPressed: refresh, child: const Text('Retry')),
      ]),
      ));
    }
    return Column(children: [
      if (_stations.isNotEmpty)
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
          child: Row(children: [
            const Text('Kitchen station'),
            const SizedBox(width: 12),
            Expanded(child: DropdownButton<String?>(
              isExpanded: true,
              value: _stationId,
              items: [
                const DropdownMenuItem<String?>(value: null, child: Text('All stations')),
                ..._stations.map((station) => DropdownMenuItem<String?>(
                  value: station['id'] as String,
                  child: Text(station['name'] as String),
                )),
              ],
              onChanged: (value) {
                setState(() => _stationId = value);
                refresh();
              },
            )),
          ]),
        ),
      Expanded(child: RefreshIndicator(
      onRefresh: refresh,
      child: tickets.isEmpty
        ? ListView(children: const [
            SizedBox(height: 140),
            Icon(Icons.soup_kitchen_outlined, size: 56),
            SizedBox(height: 12),
            Center(child: Text('No pending kitchen tickets')),
          ])
        : ListView.separated(
            padding: const EdgeInsets.all(16),
            itemCount: tickets.length,
            separatorBuilder: (_, __) => const SizedBox(height: 12),
            itemBuilder: (context, index) {
              final ticket = tickets[index];
              final id = ticket['id'] as String;
              final status = ticket['kot_status'] as String;
              final orderType = ticket['order_type'] as String;
              final table = ticket['table_name'] as String?;
              final ticketItems = items[id] ?? const [];
              return Card(child: Padding(
                padding: const EdgeInsets.all(16),
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Row(children: [
                    Expanded(child: Text(ticket['ticket_number'] as String,
                      style: Theme.of(context).textTheme.titleLarge?.copyWith(fontWeight: FontWeight.bold))),
                    Chip(label: Text(status.toUpperCase())),
                    IconButton(
                      tooltip: 'Send to thermal printer',
                      onPressed: updating.contains(id)
                          ? null
                          : () => _printThermalTicket(ticket, ticketItems),
                      icon: const Icon(Icons.print),
                    ),
                    IconButton(
                      tooltip: 'Open system print dialog',
                      onPressed: updating.contains(id)
                          ? null
                          : () => _printTicket(ticket, ticketItems),
                      icon: const Icon(Icons.print_outlined),
                    ),
                  ]),
                  Text('Order: ${ticket['order_number']} • ${orderType.replaceAll('_', ' ').toUpperCase()}${table == null ? '' : ' • $table'}'),
                  if ((ticket['order_notes'] as String?)?.isNotEmpty ?? false)
                    Padding(padding: const EdgeInsets.only(top: 6),
                      child: Text('Order note: ${ticket['order_notes']}')),
                  const Divider(height: 22),
                  for (final item in ticketItems)
                    Padding(padding: const EdgeInsets.symmetric(vertical: 5), child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        SizedBox(width: 44, child: Text('${((item['quantity_milli'] as int) / 1000).toString().replaceAll(RegExp(r'\\.0$'), '')} ×',
                          style: const TextStyle(fontWeight: FontWeight.bold))),
                        Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                          Text(item['item_name_snapshot'] as String),
                          if ((item['modifiers'] as String?)?.isNotEmpty ?? false)
                            Text(item['modifiers'] as String,
                              style: Theme.of(context).textTheme.bodySmall?.copyWith(fontWeight: FontWeight.w600)),
                          if ((item['notes'] as String?)?.isNotEmpty ?? false)
                            Text(item['notes'] as String, style: Theme.of(context).textTheme.bodySmall),
                        ])),
                      ],
                    )),
                  const SizedBox(height: 10),
                  Align(alignment: Alignment.centerRight, child: FilledButton(
                    onPressed: updating.contains(id) ? null : () async {
                      final messenger = ScaffoldMessenger.of(context);
                      setState(() => updating.add(id));
                      try {
                        await repository.updateKitchenTicketStatus(
                          actor: widget.actor, ticketId: id, status: _nextStatus(status));
                        await refresh();
                      } catch (e) {
                        if (mounted) {
                          messenger.showSnackBar(SnackBar(content: Text(e.toString())));
                        }
                      } finally {
                        if (mounted) setState(() => updating.remove(id));
                      }
                    },
                    child: Text(updating.contains(id) ? 'Updating…' : _actionLabel(status)),
                  )),
                ]),
              ));
            },
          ),
      )),
    ]);
  }
}
