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
  const KitchenPage({super.key, required this.actor, this.repository, this.enableAutoRefresh = true});
  final AuthSession actor;
  final OrderRepository? repository;
  /// Can be disabled by deterministic widget tests; production defaults to polling.
  final bool enableAutoRefresh;

  @override
  State<KitchenPage> createState() => _KitchenPageState();
}

class _KitchenPageState extends State<KitchenPage> with WidgetsBindingObserver {
  late final OrderRepository repository;
  final receiptService = ReceiptService();
  final thermalPrintService = ThermalPrintService();
  List<Map<String, Object?>> tickets = [];
  final Map<String, List<Map<String, Object?>>> items = {};
  bool loading = true;
  String? error;
  Timer? _refreshTimer;
  bool _refreshInProgress = false;
  String? _stationId;
  bool _kioskOnly = false;
  List<Map<String, Object?>> _stations = [];
  final Set<String> updating = {};

  @override
  void initState() {
    super.initState();
    repository = widget.repository ?? OrderRepository(AppDatabase.instance);
    WidgetsBinding.instance.addObserver(this);
    _initialize();
    if (widget.enableAutoRefresh) _startRefreshTimer();
  }

  /// Keep startup database reads sequential. The SQLite FFI test database and
  /// some Android SQLite implementations serialize access; starting station
  /// and ticket reads together can leave the initial refresh competing with
  /// subsequent order writes.
  Future<void> _initialize() async {
    await _loadStations();
    if (mounted) await refresh();
  }

  void _startRefreshTimer() {
    if (!widget.enableAutoRefresh) return;
    _refreshTimer?.cancel();
    _refreshTimer = Timer.periodic(const Duration(seconds: 5), (_) {
      if (mounted && !_refreshInProgress) refresh(showLoading: false);
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      if (mounted) refresh(showLoading: false);
      if (widget.enableAutoRefresh) _startRefreshTimer();
    } else {
      _refreshTimer?.cancel();
      _refreshTimer = null;
    }
  }

  Future<void> _loadStations() async {
    try {
      final rows = await repository.getKitchenStations(actor: widget.actor);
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
      final rows = await repository.getKitchenTickets(actor: widget.actor, stationId: _stationId, kioskOnly: _kioskOnly);
      final loadedItems = <String, List<Map<String, Object?>>>{};
      for (final ticket in rows) {
        final id = ticket['id'] as String;
        loadedItems[id] = await repository.getKitchenTicketItems(actor: widget.actor, ticketId: id);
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
    WidgetsBinding.instance.removeObserver(this);
    _refreshTimer?.cancel();
    super.dispose();
  }

  Future<void> _updateItemStatus(Map<String, Object?> item, String next) async {
    final itemId = item['id'] as String;
    final messenger = ScaffoldMessenger.of(context);
    setState(() => updating.add(itemId));
    try {
      await repository.updateKitchenItemStatus(
        actor: widget.actor, kotItemId: itemId, status: next);
      await refresh(showLoading: false);
    } catch (e) {
      if (mounted) messenger.showSnackBar(SnackBar(content: Text(e.toString())));
    } finally {
      if (mounted) setState(() => updating.remove(itemId));
    }
  }

  Future<void> _cancelItem(Map<String, Object?> item) async {
    final controller = TextEditingController();
    final reason = await showDialog<String>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Cancel kitchen item'),
        content: TextField(controller: controller, autofocus: true,
          maxLength: 500, decoration: const InputDecoration(
            labelText: 'Reason', hintText: 'Out of stock, customer request…')),
        actions: [
          TextButton(onPressed: () => Navigator.pop(dialogContext),
            child: const Text('Back')),
          FilledButton(onPressed: () => Navigator.pop(dialogContext, controller.text),
            child: const Text('Cancel item')),
        ],
      ),
    );
    controller.dispose();
    if (reason == null || reason.trim().isEmpty) return;
    try {
      await repository.cancelKitchenItem(actor: widget.actor,
        kotItemId: item['id'] as String, reason: reason);
      await refresh(showLoading: false);
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(e.toString())));
      }
    }
  }

  Future<void> _modifyItem(Map<String, Object?> item) async {
    final quantity = TextEditingController(
      text: ((item['quantity_milli'] as int) / 1000).toString());
    final reason = TextEditingController();
    final note = TextEditingController();
    final result = await showDialog<List<String>>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text('Modify ${item['item_name_snapshot']}'),
        content: SingleChildScrollView(child: Column(mainAxisSize: MainAxisSize.min,
          children: [
            TextField(controller: quantity, keyboardType: const TextInputType.numberWithOptions(decimal: true),
              decoration: const InputDecoration(labelText: 'New quantity')),
            TextField(controller: note, maxLength: 500,
              decoration: const InputDecoration(labelText: 'Kitchen instruction')),
            TextField(controller: reason, maxLength: 500,
              decoration: const InputDecoration(labelText: 'Modification reason')),
          ])),
        actions: [
          TextButton(onPressed: () => Navigator.pop(dialogContext),
            child: const Text('Back')),
          FilledButton(onPressed: () => Navigator.pop(dialogContext,
            [quantity.text, note.text, reason.text]), child: const Text('Issue change')),
        ],
      ),
    );
    final parsed = result == null ? null : double.tryParse(result[0]);
    quantity.dispose(); reason.dispose(); note.dispose();
    if (result == null || parsed == null || parsed <= 0 || result[2].trim().isEmpty) return;
    try {
      await repository.modifyKitchenItem(actor: widget.actor,
        kotItemId: item['id'] as String,
        quantityMilli: (parsed * 1000).round(),
        kitchenNote: result[1], reason: result[2]);
      await refresh(showLoading: false);
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(e.toString())));
      }
    }
  }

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
      Padding(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
        child: Row(children: [
          FilterChip(
            avatar: const Icon(Icons.tablet_android, size: 18),
            label: const Text('Kiosk orders only'),
            selected: _kioskOnly,
            onSelected: (value) {
              setState(() => _kioskOnly = value);
              refresh(showLoading: false);
            },
          ),
          const Spacer(),
          Text(_kioskOnly ? 'Customer kiosk queue' : 'All order sources',
            style: Theme.of(context).textTheme.labelMedium),
        ]),
      ),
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
                refresh(showLoading: false);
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
                    if (ticket['source_channel'] == 'kiosk')
                      const Chip(
                        avatar: Icon(Icons.tablet_android, size: 16),
                        label: Text('KIOSK'),
                      ),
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
                  if (ticket['source_channel'] == 'kiosk' && ticket['kiosk_token'] is int)
                    Padding(
                      padding: const EdgeInsets.only(top: 4, bottom: 6),
                      child: Text('CUSTOMER TOKEN  ${ticket['kiosk_token']}',
                        style: Theme.of(context).textTheme.titleLarge?.copyWith(
                          fontWeight: FontWeight.w900,
                          letterSpacing: 1.1,
                          color: Theme.of(context).colorScheme.primary,
                        )),
                    ),
                  Text('Order: ${ticket['order_number']} • ${orderType == 'dine_in' ? 'DINE-IN' : orderType.replaceAll('_', ' ').toUpperCase()}${table == null ? (orderType == 'takeaway' ? ' • TAKEAWAY' : '') : ' • TABLE $table'}'),
                  if ((ticket['order_notes'] as String?)?.isNotEmpty ?? false)
                    Padding(padding: const EdgeInsets.only(top: 6),
                      child: Text('Order note: ${ticket['order_notes']}')),
                  if (ticket['fired_at_utc_ms'] is int)
                    Padding(padding: const EdgeInsets.only(top: 6),
                      child: Builder(builder: (context) {
                        final fired = DateTime.fromMillisecondsSinceEpoch(
                          ticket['fired_at_utc_ms'] as int, isUtc: true);
                        final elapsed = DateTime.now().toUtc().difference(fired);
                        final target = (ticket['prep_target_minutes'] as int?) ?? 15;
                        final overdue = elapsed.inMinutes >= target && status != 'ready';
                        return Row(children: [
                          Icon(Icons.timer_outlined, size: 16,
                            color: overdue ? Theme.of(context).colorScheme.error : null),
                          const SizedBox(width: 6),
                          Text('Prep ${elapsed.inMinutes}m / ${target}m target',
                            style: TextStyle(color: overdue
                              ? Theme.of(context).colorScheme.error : null,
                              fontWeight: overdue ? FontWeight.bold : FontWeight.normal)),
                          if (overdue) const Padding(padding: EdgeInsets.only(left: 8),
                            child: Chip(label: Text('OVERDUE'))),
                        ]);
                      })),
                  const Divider(height: 22),
                  for (final item in ticketItems)
                    Padding(padding: const EdgeInsets.symmetric(vertical: 7), child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        SizedBox(width: 42, child: Text(
                          '${((item['quantity_milli'] as int) / 1000).toString()} ×',
                          style: const TextStyle(fontWeight: FontWeight.bold))),
                        Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                          Text(item['item_name_snapshot'] as String,
                            style: const TextStyle(fontWeight: FontWeight.w600)),
                          Text((item['status'] as String).toUpperCase(),
                            style: Theme.of(context).textTheme.labelSmall),
                          if ((item['modifiers'] as String?)?.isNotEmpty ?? false)
                            Text(item['modifiers'] as String,
                              style: Theme.of(context).textTheme.bodySmall?.copyWith(fontWeight: FontWeight.w600)),
                          if ((item['notes'] as String?)?.isNotEmpty ?? false)
                            Text(item['notes'] as String, style: Theme.of(context).textTheme.bodySmall),
                          if ((item['last_change_reason'] as String?)?.isNotEmpty ?? false)
                            Text('${item['last_change_type'] == 'item_cancelled' ? 'Cancellation' : 'Kitchen change'}: ${item['last_change_reason']}',
                              style: Theme.of(context).textTheme.bodySmall?.copyWith(
                                color: Theme.of(context).colorScheme.secondary,
                                fontWeight: FontWeight.w600)),
                          if ((item['last_change_note'] as String?)?.isNotEmpty ?? false)
                            Text('Updated instruction: ${item['last_change_note']}',
                              style: Theme.of(context).textTheme.bodySmall),

                        ])),
                        if (!['served', 'cancelled'].contains(item['status']))
                          PopupMenuButton<String>(
                            tooltip: 'Kitchen item actions',
                            onSelected: (action) {
                              if (action == 'modify') _modifyItem(item);
                              if (action == 'cancel') _cancelItem(item);
                            },
                            itemBuilder: (_) => const [
                              PopupMenuItem(value: 'modify', child: Text('Issue modification')),
                              PopupMenuItem(value: 'cancel', child: Text('Cancel item')),
                            ],
                          ),
                        if (!['served', 'cancelled', 'ready'].contains(item['status']))
                          IconButton(
                            tooltip: 'Advance item status',
                            onPressed: updating.contains(item['id'])
                              ? null : () => _updateItemStatus(item, switch (item['status']) {
                                'queued' => 'preparing',
                                'preparing' => 'ready',
                                _ => 'served',
                              }),
                            icon: const Icon(Icons.check_circle_outline),
                          ),
                        if (item['status'] == 'ready')
                          IconButton(tooltip: 'Mark item served',
                            onPressed: updating.contains(item['id']) ? null
                              : () => _updateItemStatus(item, 'served'),
                            icon: const Icon(Icons.room_service_outlined)),
                      ],
                    )),

                ]),
              ));
            },
          ),
      )),
    ]);
  }
}
