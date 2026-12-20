// ignore_for_file: prefer_interpolation_to_compose_strings, curly_braces_in_flow_control_structures
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import '../services/cloud_sync_runtime.dart';

import '../widgets/pos_responsive.dart';
import 'package:printing/printing.dart';

import '../data/app_database.dart';
import '../data/auth_repository.dart';
import '../data/order_repository.dart';
import '../data/advanced_billing_repository.dart';
import '../services/receipt_service.dart';
import '../services/thermal_print_service.dart';

class OrdersPage extends StatefulWidget {
  const OrdersPage({super.key, required this.actor});
  final AuthSession actor;

  @override
  State<OrdersPage> createState() => _OrdersPageState();
}

class _OrdersPageState extends State<OrdersPage> {
  final repository = OrderRepository(AppDatabase.instance);
  final advancedBilling = AdvancedBillingRepository(AppDatabase.instance);
  final receiptService = ReceiptService();
  final thermalPrintService = ThermalPrintService();
  List<Map<String, Object?>> orders = [];
  bool loading = true;
  String? error;
  String filter = 'all';
  String ordersView = 'all';
  DateTimeRange? dateRange;
  final Set<String> updating = {};

  @override
  void dispose() {
    CloudSyncRuntime.instance.revision.removeListener(_onCloudChange);
    super.dispose();
  }

  void _onCloudChange() {
    if (!mounted) return;
    refresh(showLoading: false);
  }

  @override
  void initState() {
    super.initState();
    CloudSyncRuntime.instance.revision.addListener(_onCloudChange);
    refresh();
  }

  Future<void> refresh({bool showLoading = true}) async {
    // Keep filter controls mounted while a DropdownButton popup is closing.
    if (mounted && showLoading) setState(() { loading = true; error = null; });
    else if (mounted) setState(() => error = null);
    try {
      final rows = await repository.getOrders(
        actor: widget.actor, status: filter == 'all' ? null : filter);
      if (!mounted) return;
      setState(() { orders = rows; loading = false; });
    } catch (e) {
      if (!mounted) return;
      setState(() { error = e.toString(); loading = false; });
    }
  }

  bool get canViewBillAmounts => widget.actor.can(PosPermission.viewBillAmounts) || widget.actor.can(PosPermission.viewSalesAmounts) || widget.actor.can(PosPermission.collectPayments);
  bool get canCollectPayments => widget.actor.can(PosPermission.collectPayments);

  String money(Object? value) {
    final paise = value is int ? value : 0;
    final rupees = (paise / 100).toStringAsFixed(2);
    return '₹$rupees';
  }

  String label(String value) => value.replaceAll('_', ' ').toUpperCase();

  String date(Object? value) {
    final ms = value is int ? value : 0;
    final d = DateTime.fromMillisecondsSinceEpoch(ms).toLocal();
    return '${d.day.toString().padLeft(2, '0')}/${d.month.toString().padLeft(2, '0')}/${d.year}  ${d.hour.toString().padLeft(2, '0')}:${d.minute.toString().padLeft(2, '0')}';
  }

  bool canComplete(Map<String, Object?> order) {
    if (!widget.actor.can(PosPermission.completeOrders)) return false;
    if (order['payment_status'] != 'paid') return false;
    final status = order['status'] as String;
    if (order['order_type'] == 'dine_in') return status == 'served';
    return status == 'ready' || status == 'served';
  }

  bool canCancel(Map<String, Object?> order) =>
      widget.actor.can(PosPermission.takeOrders) &&
      order['payment_status'] == 'unpaid' &&
      !['served', 'completed', 'cancelled'].contains(order['status']);

  Future<void> _changeStatus(Map<String, Object?> order, {required bool complete}) async {
    final id = order['id'] as String;
    final messenger = ScaffoldMessenger.of(context);
    setState(() => updating.add(id));
    try {
      if (complete) {
        await repository.completeOrder(actor: widget.actor, orderId: id);
      } else {
        await repository.cancelOrder(actor: widget.actor, orderId: id);
      }
      await refresh();
      if (mounted) {
        messenger.showSnackBar(SnackBar(
          content: Text(complete ? 'Order completed.' : 'Order cancelled.'),
        ));
      }
    } catch (e) {
      if (mounted) {
        messenger.showSnackBar(SnackBar(content: Text(e.toString())));
      }
    } finally {
      if (mounted) setState(() => updating.remove(id));
    }
  }


  int? _parseOrderPaymentAmount(String value) {
    final parts = value.trim().split('.');
    if (parts.length > 2 || parts.any((part) => part.isEmpty)) return null;
    final whole = int.tryParse(parts[0]);
    if (whole == null || whole < 0 || whole > 90000000000000) return null;
    if (parts.length == 1) return whole * 100;
    if (parts[1].length > 2 || int.tryParse(parts[1]) == null) return null;
    return whole * 100 + int.parse(parts[1].padRight(2, '0'));
  }

  Future<void> _collectOrderPayment(Map<String, Object?> order) async {
    final orderId = order['id'] as String;
    if (updating.contains(orderId)) return;
    final messenger = ScaffoldMessenger.of(context);
    // Lock the row before opening the dialog. This prevents a second tap from
    // creating another payment flow while the first cashier action is pending.
    setState(() => updating.add(orderId));
    try {
      final splitBills = await advancedBilling.getSplitBills(orderId, actor: widget.actor);
      if (splitBills.isNotEmpty) {
        if (mounted) messenger.showSnackBar(const SnackBar(
          content: Text('This order has split bills. Collect payment against each bill in Order Details.'),
        ));
        return;
      }
      final total = order['total_paise'] as int;
      final paid = order['paid_paise'] as int? ?? 0;
      final balance = total - paid;
      if (balance <= 0 || !mounted) return;

      final amount = TextEditingController(text: (balance / 100).toStringAsFixed(2));
      final reference = TextEditingController();
      String method = 'cash';
      String? validation;
      final selected = await showDialog<Map<String, Object?>>(
        context: context,
        builder: (dialogContext) => StatefulBuilder(
          builder: (context, refreshDialog) => AlertDialog(
            title: Text('Collect payment • ${order['order_number']}'),
            content: Column(mainAxisSize: MainAxisSize.min, children: [
              Text('Outstanding balance: ${money(balance)}'),
              DropdownButtonFormField<String>(
                initialValue: method,
                decoration: const InputDecoration(labelText: 'Payment method'),
                items: const [
                  DropdownMenuItem(value: 'cash', child: Text('Cash')),
                  DropdownMenuItem(value: 'upi', child: Text('UPI')),
                  DropdownMenuItem(value: 'card', child: Text('Card')),
                ],
                onChanged: (value) { if (value != null) refreshDialog(() => method = value); },
              ),
              TextField(controller: amount,
                keyboardType: const TextInputType.numberWithOptions(decimal: true),
                decoration: const InputDecoration(labelText: 'Amount received (₹)')),
              TextField(controller: reference,
                decoration: const InputDecoration(labelText: 'Reference (optional)')),
              if (validation != null) Text(validation!,
                style: TextStyle(color: Theme.of(context).colorScheme.error)),
            ]),
            actions: [
              TextButton(onPressed: () => Navigator.pop(dialogContext),
                child: const Text('Cancel')),
              FilledButton(onPressed: () {
                final value = _parseOrderPaymentAmount(amount.text);
                if (value == null || value <= 0 || value > balance) {
                  refreshDialog(() => validation =
                    'Enter an amount between ₹0.01 and the outstanding balance.');
                  return;
                }
                Navigator.pop(dialogContext, {
                  'amount_paise': value,
                  'method': method,
                  'reference': reference.text.trim(),
                });
              }, child: const Text('Record payment')),
            ],
          ),
        ),
      );
      amount.dispose();
      reference.dispose();
      if (selected == null || !mounted) return;

      await repository.recordPayment(
        actor: widget.actor,
        orderId: orderId,
        idempotencyKey: 'order-payment-' +
          DateTime.now().microsecondsSinceEpoch.toString(),
        method: selected['method'] as String,
        amountPaise: selected['amount_paise'] as int,
        referenceNumber: (selected['reference'] as String).toString().isEmpty
          ? null : selected['reference'] as String,
      );

      // Collect & Close is a single cashier workflow for orders that have
      // already completed service. Close only after the captured payment has
      // brought the order balance to zero; never close a still-preparing order.
      final refreshedOrders = await repository.getOrders(actor: widget.actor);
      Map<String, Object?>? latest;
      for (final row in refreshedOrders) {
        if (row['id'] == orderId) {
          latest = row;
          break;
        }
      }
      final canCloseNow = latest != null &&
          latest['payment_status'] == 'paid' &&
          latest['status'] == 'served' &&
          widget.actor.can(PosPermission.completeOrders);
      if (canCloseNow) {
        await repository.completeOrder(actor: widget.actor, orderId: orderId);
      }
      await refresh();
      if (mounted) messenger.showSnackBar(SnackBar(
        content: Text(canCloseNow
          ? 'Payment collected and order closed successfully.'
          : 'Order payment recorded successfully.'),
      ));
    } catch (e) {
      if (mounted) messenger.showSnackBar(SnackBar(
        content: Text('Could not collect order payment: $e'),
      ));
    } finally {
      if (mounted) setState(() => updating.remove(orderId));
    }
  }

  Future<void> _refundOrder(Map<String, Object?> order) async {
    final reason = await showDialog<String>(
      context: context,
      useRootNavigator: true,
      builder: (_) => _RefundReasonDialog(
        amountLabel: canViewBillAmounts
            ? money(order['paid_paise'])
            : 'the recorded payment amount',
      ),
    );
    if (reason == null || !mounted) return;
    final id = order['id'] as String;
    final messenger = ScaffoldMessenger.of(context);
    setState(() => updating.add(id));
    try {
      final amount = await repository.refundOrder(
        actor: widget.actor, orderId: id, reason: reason);
      await refresh();
      if (mounted) {
        messenger.showSnackBar(
          SnackBar(content: Text(canViewBillAmounts
              ? 'Refund recorded: ${money(amount)}'
              : 'Refund recorded successfully.')), 
        );
      }
    } catch (e) {
      if (mounted) {
        messenger.showSnackBar(SnackBar(content: Text(e.toString())));
      }
    } finally {
      if (mounted) setState(() => updating.remove(id));
    }
  }

  Future<void> _printThermalReceipt(
    Map<String, Object?> order,
    List<Map<String, Object?>> items,
    List<Map<String, Object?>> payments,
  ) async {
    final messenger = ScaffoldMessenger.of(context);
    try {
      final settings = await thermalPrintService.readSettings();
      final paperWidth = int.tryParse(settings['paperWidth'] ?? '') ?? 80;
      final bytes = await thermalPrintService.buildReceipt(
        order: order,
        items: items,
        payments: payments,
        paperWidthMm: paperWidth,
      );
      await thermalPrintService.printConfigured(bytes);
      await advancedBilling.recordReceiptPrint(
        actor: widget.actor, orderId: order['id'] as String, format: 'thermal',
        idempotencyKey: 'thermal-receipt-' + DateTime.now().microsecondsSinceEpoch.toString(),
      );
      if (mounted) {
        messenger.showSnackBar(
          const SnackBar(content: Text('Receipt data sent to the configured thermal printer.')),
        );
      }
    } catch (e) {
      if (mounted) {
        messenger.showSnackBar(
          SnackBar(content: Text('Thermal receipt failed: $e')),
        );
      }
    }
  }

  int? _parseSplitQuantity(String value) {
    final parts = value.trim().split('.');
    if (parts.length > 2 || parts.any((p) => p.isEmpty)) return null;
    final whole = int.tryParse(parts[0]);
    if (whole == null || whole < 0) return null;
    if (parts.length == 1) return whole * 1000;
    if (parts[1].length > 3 || int.tryParse(parts[1]) == null) return null;
    return whole * 1000 + int.parse(parts[1].padRight(3, '0'));
  }

  Future<void> _splitOrder(Map<String, Object?> order, List<Map<String, Object?>> items) async {
    // The cashier can add as many bills as required. Quantities are entered
    // per item and bill; validation requires every source quantity exactly once.
    final controllers = <List<TextEditingController>>[];
    void addBill() {
      final column = <TextEditingController>[];
      for (var i = 0; i < items.length; i++) {
        column.add(TextEditingController(text: '0'));
      }
      controllers.add(column);
    }
    addBill();
    addBill();
    for (var i = 0; i < items.length; i++) {
      final quantity = items[i]['quantity_milli'] as int;
      final first = quantity ~/ 2;
      controllers[0][i].text = (first / 1000).toStringAsFixed(3);
      controllers[1][i].text = ((quantity - first) / 1000).toStringAsFixed(3);
    }

    String? validation;
    final allocations = await showDialog<List<List<SplitBillLineInput>>>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (context, refreshDialog) => AlertDialog(
          title: const Text('Split order into bills'),
          content: SizedBox(
            width: PosResponsive.dialogWidth(context, maxWidth: 620),
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text('Allocate each item quantity across two or more bills. Every quantity must be assigned exactly once.'),
                  const SizedBox(height: 12),
                  for (var billIndex = 0; billIndex < controllers.length; billIndex++)
                    Row(
                      children: [
                        Expanded(child: Text('Bill ${billIndex + 1}', style: const TextStyle(fontWeight: FontWeight.bold))),
                        if (controllers.length > 2)
                          IconButton(
                            tooltip: 'Remove bill ${billIndex + 1}',
                            onPressed: () => refreshDialog(() {
                              final removed = controllers.removeAt(billIndex);
                              for (final controller in removed) { controller.dispose(); }
                            }),
                            icon: const Icon(Icons.remove_circle_outline),
                          ),
                      ],
                    ),
                  for (var itemIndex = 0; itemIndex < items.length; itemIndex++)
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 8),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text('${items[itemIndex]['item_name_snapshot']} • total ${((items[itemIndex]['quantity_milli'] as int) / 1000).toStringAsFixed(3)}'),
                          Wrap(
                            spacing: 8,
                            runSpacing: 6,
                            children: [
                              for (var billIndex = 0; billIndex < controllers.length; billIndex++)
                                SizedBox(
                                  width: 112,
                                  child: TextField(
                                    controller: controllers[billIndex][itemIndex],
                                    keyboardType: const TextInputType.numberWithOptions(decimal: true),
                                    decoration: InputDecoration(
                                      labelText: 'Bill ${billIndex + 1} qty',
                                      isDense: true,
                                    ),
                                  ),
                                ),
                            ],
                          ),
                        ],
                      ),
                    ),
                  OutlinedButton.icon(
                    onPressed: controllers.length >= 10
                      ? null
                      : () => refreshDialog(() {
                          addBill();
                          validation = null;
                        }),
                    icon: const Icon(Icons.add),
                    label: const Text('Add another bill'),
                  ),
                  if (validation != null)
                    Padding(
                      padding: const EdgeInsets.only(top: 8),
                      child: Text(validation!, style: TextStyle(color: Theme.of(context).colorScheme.error)),
                    ),
                ],
              ),
            ),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(dialogContext), child: const Text('Cancel')),
            FilledButton(
              onPressed: () {
                final result = <List<SplitBillLineInput>>[];
                for (var billIndex = 0; billIndex < controllers.length; billIndex++) {
                  final lines = <SplitBillLineInput>[];
                  for (var itemIndex = 0; itemIndex < items.length; itemIndex++) {
                    final quantity = _parseSplitQuantity(controllers[billIndex][itemIndex].text);
                    if (quantity == null) {
                      refreshDialog(() => validation = 'Enter valid quantities with up to three decimal places.');
                      return;
                    }
                    if (quantity > 0) {
                      lines.add(SplitBillLineInput(
                        orderItemId: items[itemIndex]['id'] as String,
                        quantityMilli: quantity,
                      ));
                    }
                  }
                  if (lines.isEmpty) {
                    refreshDialog(() => validation = 'Every bill must contain at least one item or quantity.');
                    return;
                  }
                  result.add(lines);
                }
                for (var itemIndex = 0; itemIndex < items.length; itemIndex++) {
                  final expected = items[itemIndex]['quantity_milli'] as int;
                  final allocated = controllers.fold<int>(
                    0,
                    (sum, column) => sum + (_parseSplitQuantity(column[itemIndex].text) ?? -expected - 1),
                  );
                  if (allocated != expected) {
                    refreshDialog(() => validation = 'Bill quantities must add up exactly to the original quantity for every item.');
                    return;
                  }
                }
                Navigator.pop(dialogContext, result);
              },
              child: const Text('Create bills'),
            ),
          ],
        ),
      ),
    );
    for (final column in controllers) {
      for (final controller in column) { controller.dispose(); }
    }
    if (allocations == null || !mounted) return;
    try {
      final bills = await advancedBilling.createSplitBills(
        actor: widget.actor,
        orderId: order['id'] as String,
        idempotencyKey: 'ui-split-' + DateTime.now().microsecondsSinceEpoch.toString(),
        bills: allocations,
      );
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Created ${bills.length} split bills.')),
        );
        await _showDetails(order);
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(e.toString())));
      }
    }
  }

  int? _parseRupeesAmount(String value) {
    final parts = value.trim().split('.');
    if (parts.length > 2 || parts.any((p) => p.isEmpty)) return null;
    final whole = int.tryParse(parts[0]);
    if (whole == null || whole < 0) return null;
    if (parts.length == 1) return whole * 100;
    if (parts[1].length > 2 || int.tryParse(parts[1]) == null) return null;
    return whole * 100 + int.parse(parts[1].padRight(2, '0'));
  }

  Future<void> _collectSplitBillPayment(
    Map<String, Object?> order, Map<String, Object?> bill,
  ) async {
    final billId = bill['id'] as String;
    final paid = await advancedBilling.getBillPaidPaise(billId, actor: widget.actor);
    final balance = (bill['total_paise'] as int) - paid;
    if (balance <= 0 || !mounted) return;
    final amount = TextEditingController(text: (balance / 100).toStringAsFixed(2));
    final reference = TextEditingController();
    String method = 'cash';
    String? validation;
    final selected = await showDialog<Map<String, Object?>>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(builder: (context, refreshDialog) =>
        AlertDialog(
          title: Text('Collect payment • ' + (bill['bill_number'] as String)),
          content: Column(mainAxisSize: MainAxisSize.min, children: [
            Text('Outstanding: ' + money(balance)),
            DropdownButtonFormField<String>(
              initialValue: method,
              decoration: const InputDecoration(labelText: 'Payment method'),
              items: const [
                DropdownMenuItem(value: 'cash', child: Text('Cash')),
                DropdownMenuItem(value: 'upi', child: Text('UPI')),
                DropdownMenuItem(value: 'card', child: Text('Card')),
              ],
              onChanged: (value) { if (value != null) refreshDialog(() => method = value); },
            ),
            TextField(controller: amount, keyboardType: const TextInputType.numberWithOptions(decimal: true),
              decoration: const InputDecoration(labelText: 'Amount received (₹)')),
            TextField(controller: reference, decoration: const InputDecoration(labelText: 'Reference (optional)')),
            if (validation != null) Text(validation!,
              style: TextStyle(color: Theme.of(context).colorScheme.error)),
          ]),
          actions: [
            TextButton(onPressed: () => Navigator.pop(dialogContext), child: const Text('Cancel')),
            FilledButton(onPressed: () {
              final value = _parseRupeesAmount(amount.text);
              if (value == null || value <= 0 || value > balance) {
                refreshDialog(() => validation = 'Enter an amount between ₹0.01 and the outstanding balance.');
                return;
              }
              Navigator.pop(dialogContext, {'amount_paise': value, 'method': method,
                'reference': reference.text.trim()});
            }, child: const Text('Record payment')),
          ],
        )),
    );
    amount.dispose(); reference.dispose();
    if (selected == null || !mounted) return;
    try {
      await advancedBilling.recordBillPayment(actor: widget.actor, billId: billId,
        idempotencyKey: 'bill-pay-' + DateTime.now().microsecondsSinceEpoch.toString(),
        method: selected['method'] as String,
        amountPaise: selected['amount_paise'] as int,
        referenceNumber: (selected['reference'] as String).isEmpty ? null : selected['reference'] as String);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Bill payment recorded.')));
        await _showDetails(order);
      }
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(e.toString())));
    }
  }

  Future<void> _printSplitBill(
    Map<String, Object?> order, Map<String, Object?> bill,
  ) async {
    final billId = bill['id'] as String;
    try {
      final items = await advancedBilling.getSplitBillItems(billId, actor: widget.actor);
      final payments = await advancedBilling.getBillPayments(billId, actor: widget.actor);
      final bytes = await receiptService.buildSplitBillReceiptPdf(
        order: order, bill: bill, items: items, payments: payments);
      final printed = await Printing.layoutPdf(
        name: 'Receipt-' + (bill['bill_number'] as String),
        onLayout: (_) async => bytes,
      );
      if (printed == true) {
        await advancedBilling.recordReceiptPrint(
          actor: widget.actor, orderId: order['id'] as String,
          billId: billId, format: 'pdf',
          idempotencyKey: 'split-pdf-' + DateTime.now().microsecondsSinceEpoch.toString(),
        );
      }
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Could not print split bill: ' + e.toString())));
    }
  }

  Future<void> _printSplitBillThermal(
    Map<String, Object?> order,
    Map<String, Object?> bill,
  ) async {
    final messenger = ScaffoldMessenger.of(context);
    final billId = bill['id'] as String;
    try {
      final items = await advancedBilling.getSplitBillItems(billId, actor: widget.actor);
      final payments = await advancedBilling.getBillPayments(billId, actor: widget.actor);
      final settings = await thermalPrintService.readSettings();
      final paperWidth = int.tryParse(settings['paperWidth'] ?? '') ?? 80;
      final bytes = await thermalPrintService.buildSplitBillReceipt(
        order: order,
        bill: bill,
        items: items,
        payments: payments,
        paperWidthMm: paperWidth,
      );
      await thermalPrintService.printConfigured(bytes);
      await advancedBilling.recordReceiptPrint(
        actor: widget.actor,
        orderId: order['id'] as String,
        billId: billId,
        format: 'thermal',
        idempotencyKey: 'split-thermal-' +
            DateTime.now().microsecondsSinceEpoch.toString(),
      );
      if (mounted) {
        messenger.showSnackBar(const SnackBar(
          content: Text('Split-bill receipt sent to the configured printer.'),
        ));
      }
    } catch (e) {
      if (mounted) {
        messenger.showSnackBar(
          SnackBar(content: Text('Split-bill thermal print failed: $e')),
        );
      }
    }
  }

  Future<void> _showDetails(Map<String, Object?> order) async {
    final id = order['id'] as String;
    final messenger = ScaffoldMessenger.of(context);
    try {
      final items = await repository.getOrderItems(id, actor: widget.actor);
      final payments = canViewBillAmounts
          ? await repository.getOrderPayments(id, actor: widget.actor)
          : <Map<String, Object?>>[];
      final splitBills = (canViewBillAmounts || canCollectPayments)
          ? await advancedBilling.getSplitBills(id, actor: widget.actor)
          : <Map<String, Object?>>[];
      final receiptHistory = canViewBillAmounts
          ? await advancedBilling.getReceiptPrintHistory(id, actor: widget.actor)
          : <Map<String, Object?>>[];
      if (!mounted) return;
      final detailsAction = await showDialog<String>(context: context, builder: (dialogContext) {
        return AlertDialog(
          title: Text('Order ${order['order_number']}'),
          content: SizedBox(
            width: PosResponsive.dialogWidth(context, maxWidth: 520),
            child: SingleChildScrollView(child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text('${label(order['order_type'] as String)} • ${label(order['status'] as String)}'),
                Text('Payment: ${label(order['payment_status'] as String)}'),
                if (order['table_name'] != null) Text('Table: ${order['table_name']}'),
                Text('Placed: ${date(order['created_at_utc_ms'])}'),
                if ((order['customer_name'] as String?)?.isNotEmpty ?? false)
                  Text('Customer: ${order['customer_name']}'),
                if ((order['customer_phone'] as String?)?.isNotEmpty ?? false)
                  Text('Phone: ${order['customer_phone']}'),
                if ((order['notes'] as String?)?.isNotEmpty ?? false)
                  Text('Note: ${order['notes']}'),
                const Divider(),
                const Text('ITEMS', style: TextStyle(fontWeight: FontWeight.bold)),
                for (final item in items)
                  Padding(padding: const EdgeInsets.symmetric(vertical: 5), child: Row(
                    children: [
                      Expanded(child: Text('${item['item_name_snapshot']} × ${(item['quantity_milli'] as int) / 1000}')),
                      if (canViewBillAmounts) Text(money(item['line_total_paise'])),
                    ],
                  )),
                if (splitBills.isNotEmpty) ...[
                  const Divider(),
                  const Text('SPLIT BILLS', style: TextStyle(fontWeight: FontWeight.bold)),
                  for (final bill in splitBills)
                    Padding(padding: const EdgeInsets.symmetric(vertical: 3),
                      child: Row(children: [
                        Expanded(child: Text((bill['bill_number'] as String) + ' • ' +
                          (canViewBillAmounts ? money(bill['total_paise']) + ' • ' : '') + label(bill['status'] as String))),
                        if (canViewBillAmounts) ...[
                          TextButton(onPressed: () {
                            Navigator.pop(dialogContext);
                            _printSplitBill(order, bill);
                          }, child: const Text('Print')),
                          TextButton(onPressed: () {
                            Navigator.pop(dialogContext);
                            _printSplitBillThermal(order, bill);
                          }, child: const Text('Thermal')),
                        ],
                        if (bill['status'] == 'open' && canCollectPayments)
                          TextButton(onPressed: () {
                            Navigator.pop(dialogContext);
                            _collectSplitBillPayment(order, bill);
                          }, child: const Text('Collect')),
                      ])),
                ],
                const Divider(),
                const Text('PAYMENTS', style: TextStyle(fontWeight: FontWeight.bold)),
                if (payments.isEmpty) const Text('No payments recorded.'),
                for (final payment in payments)
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 3),
                    child: Text(
                      label(payment['payment_method'] as String) +
                      (canViewBillAmounts ? ' • ${money(payment['amount_paise'])}' : '') +
                      ' • ' + label(payment['status'] as String),
                    ),
                  ),
                const Divider(),
                if (canViewBillAmounts) ...[
                  _totalRow('Subtotal', money(order['subtotal_paise'])),
                  _totalRow('Discount', money(order['discount_paise'])),
                  _totalRow('Tax', money(order['tax_paise'])),
                  _totalRow('Service charge', money(order['service_charge_paise'])),
                  _totalRow('Total', money(order['total_paise'])),
                  _totalRow('Paid', money(order['paid_paise'])),
                  _totalRow('Balance', money((order['total_paise'] as int) - (order['paid_paise'] as int))),
                ],
                if (receiptHistory.isNotEmpty) ...[
                  const Divider(),
                  const Text('RECEIPT HISTORY', style: TextStyle(fontWeight: FontWeight.bold)),
                  for (final receipt in receiptHistory)
                    Text(label(receipt['format'] as String) + ' • ' + date(receipt['created_at_utc_ms'])),
                ],
              ],
            )),
          ),
          actions: [
            if (canCollectPayments && splitBills.isEmpty && payments.isEmpty && order['status'] != 'cancelled')
              TextButton.icon(
                onPressed: () {
                  Navigator.pop(dialogContext);
                  _splitOrder(order, items);
                },
                icon: const Icon(Icons.call_split),
                label: const Text('Split into bills'),
              ),
            if (canViewBillAmounts) ...[
              TextButton.icon(
                onPressed: () => _printThermalReceipt(order, items, payments),
                icon: const Icon(Icons.print),
                label: const Text('Thermal print'),
              ),
              TextButton.icon(
                onPressed: () async {
                  try {
                    final bytes = await receiptService.buildReceiptPdf(
                      order: order, items: items, payments: payments);
                    final printed = await Printing.layoutPdf(
                      name: 'Receipt-${order['order_number']}',
                      onLayout: (_) async => bytes,
                    );
                    if (printed == true) {
                      await advancedBilling.recordReceiptPrint(
                        actor: widget.actor, orderId: order['id'] as String, format: 'pdf',
                        idempotencyKey: 'pdf-receipt-' + DateTime.now().microsecondsSinceEpoch.toString(),
                      );
                    }
                  } catch (e) {
                    if (mounted) {
                      messenger.showSnackBar(
                        SnackBar(content: Text('Could not open print dialog: $e')),
                      );
                    }
                  }
                },
                icon: const Icon(Icons.print_outlined),
                label: const Text('Print receipt'),
              ),
            ],
            if (['owner', 'manager'].contains(widget.actor.user.role) &&
                order['payment_status'] == 'paid')
              TextButton.icon(
                onPressed: () => Navigator.pop(dialogContext, 'refund'),
                icon: const Icon(Icons.currency_exchange),
                label: const Text('Refund full amount'),
              ),
            TextButton(onPressed: () => Navigator.pop(dialogContext),
              child: const Text('Close')),
          ],
        );
      });
      // Wait until the order-details route is fully removed before opening
      // the refund dialog. Stacking dialogs during the same route transition
      // can trigger Flutter's inherited-element deactivation assertion.
      if (detailsAction == 'refund' && mounted) {
        await _refundOrder(order);

      }
    } catch (e) {
      if (mounted) messenger.showSnackBar(SnackBar(content: Text(e.toString())));
    }
  }

  Widget _totalRow(String title, String value) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 2),
    child: Row(children: [Expanded(child: Text(title)), Text(value,
      style: const TextStyle(fontWeight: FontWeight.w600))]),
  );

  @override
  Widget build(BuildContext context) {
    final runningOrders = orders.where((o) => !['completed', 'cancelled'].contains(o['status'])).toList();
    final pendingOrders = orders.where((o) => ['placed', 'preparing'].contains(o['status'])).toList();
    final visibleOrders = orders.where((o) {
      final active = !['completed', 'cancelled'].contains(o['status']);
      if (ordersView == 'running' && !active) return false;
      if (ordersView == 'tables' && (o['order_type'] != 'dine_in' || !active || o['table_name'] == null)) return false;
      if (dateRange != null) {
        final d = DateTime.fromMillisecondsSinceEpoch(o['created_at_utc_ms'] as int).toLocal();
        final from = DateTime(dateRange!.start.year, dateRange!.start.month, dateRange!.start.day);
        final to = DateTime(dateRange!.end.year, dateRange!.end.month, dateRange!.end.day, 23, 59, 59, 999);
        if (d.isBefore(from) || d.isAfter(to)) return false;
      }
      return true;
    }).toList();
    return Column(children: [
      Padding(
        padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
        child: Row(children: [
          Expanded(child: Text('Order history',
            style: Theme.of(context).textTheme.headlineSmall?.copyWith(fontWeight: FontWeight.bold))),
          IconButton(tooltip: 'Refresh', onPressed: refresh, icon: const Icon(Icons.refresh)),
        ]),
      ),
      Padding(padding: const EdgeInsets.symmetric(horizontal: 12), child: Row(children: [
        Expanded(child: Card(child: ListTile(dense: true, leading: const Icon(Icons.receipt_long), title: Text('${orders.length}'), subtitle: const Text('All orders')))),
        Expanded(child: Card(child: ListTile(dense: true, leading: const Icon(Icons.timelapse), title: Text('${runningOrders.length}'), subtitle: const Text('Running')))),
        Expanded(child: Card(child: ListTile(dense: true, leading: const Icon(Icons.pending_actions), title: Text('${pendingOrders.length}'), subtitle: const Text('Pending')))),
      ])),
      Padding(padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4), child: SegmentedButton<String>(
        segments: const [
          ButtonSegment(value: 'all', label: Text('All Orders')),
          ButtonSegment(value: 'running', label: Text('Running')),
          ButtonSegment(value: 'tables', label: Text('Tables')),
        ],
        selected: {ordersView},
        showSelectedIcon: false,
        onSelectionChanged: (v) => setState(() => ordersView = v.first),
      )),

      Padding(
        padding: EdgeInsets.symmetric(horizontal: PosResponsive.pagePadding(context)),
        child: Row(children: [
          Expanded(child: DropdownButtonFormField<String>(
          initialValue: filter,
          decoration: const InputDecoration(labelText: 'Show orders', border: OutlineInputBorder(), isDense: true),
          items: const [
            DropdownMenuItem(value: 'all', child: Text('All orders')),
            DropdownMenuItem(value: 'placed', child: Text('Placed')),
            DropdownMenuItem(value: 'preparing', child: Text('Preparing')),
            DropdownMenuItem(value: 'ready', child: Text('Ready')),
            DropdownMenuItem(value: 'served', child: Text('Served')),
            DropdownMenuItem(value: 'completed', child: Text('Completed')),
            DropdownMenuItem(value: 'cancelled', child: Text('Cancelled')),
          ],
          onChanged: (value) {
            if (value != null) setState(() { filter = value; });
            refresh(showLoading: false);
          },
        )),
        const SizedBox(width: 8),
        OutlinedButton.icon(
          onPressed: () async {
            final selected = await showDateRangePicker(context: context,
              firstDate: DateTime(2020), lastDate: DateTime.now().add(const Duration(days: 365)),
              initialDateRange: dateRange);
            if (mounted) setState(() => dateRange = selected);
          },
          icon: const Icon(Icons.date_range),
          label: Text(dateRange == null ? 'Dates' : 'Filtered'),
        ),
        if (dateRange != null) IconButton(onPressed: () => setState(() => dateRange = null), icon: const Icon(Icons.close)),
        ]),
      ),
      const SizedBox(height: 8),
      Expanded(child: loading
        ? const Center(child: CircularProgressIndicator())
        : error != null
          ? Center(child: Column(mainAxisSize: MainAxisSize.min, children: [
              Text(error!), const SizedBox(height: 8),
              OutlinedButton(onPressed: refresh, child: const Text('Retry')),
            ]))
          : visibleOrders.isEmpty
            ? const Center(child: Text('No orders found for this filter.'))
            : RefreshIndicator(
                onRefresh: refresh,
                child: ListView.separated(
                  padding: const EdgeInsets.all(16),
                  itemCount: visibleOrders.length,
                  separatorBuilder: (_, __) => const SizedBox(height: 8),
                  itemBuilder: (context, index) {
                    final order = visibleOrders[index];
                    final id = order['id'] as String;
                    final status = order['status'] as String;
                    final busy = updating.contains(id);
                    final table = order['table_name'] as String?;
                    final paid = order['paid_paise'] as int? ?? 0;
                    final total = order['total_paise'] as int;
                    return Card(child: Padding(
                      padding: const EdgeInsets.all(14),
                      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                        Row(children: [
                          Expanded(child: Text(order['order_number'] as String,
                            style: Theme.of(context).textTheme.titleMedium?.copyWith(fontWeight: FontWeight.bold))),
                          Chip(label: Text(label(status))),
                        ]),
                        Text('${label(order['order_type'] as String)}${table == null ? '' : ' • $table'} • ${date(order['created_at_utc_ms'])}'),
                        const SizedBox(height: 5),
                        Row(children: [
                          if (canViewBillAmounts) Expanded(child: Text('Total ${money(total)}')),
                          if (canViewBillAmounts) Text('Paid ${money(paid)}'),
                        ]),
                        Row(children: [
                          Expanded(child: Text('Payment: ${label(order['payment_status'] as String)}')),
                          if (canViewBillAmounts) Text('Balance ${money(total - paid)}',
                            style: TextStyle(color: total == paid ? Colors.green : Theme.of(context).colorScheme.error,
                              fontWeight: FontWeight.w600)),
                        ]),
                        const SizedBox(height: 8),
                        Wrap(spacing: 8, runSpacing: 4, alignment: WrapAlignment.end, children: [
                          OutlinedButton.icon(onPressed: () => _showDetails(order),
                            icon: const Icon(Icons.receipt_long), label: const Text('Details')),
                          if (canCollectPayments &&
                              (order['payment_status'] == 'unpaid' || order['payment_status'] == 'partial'))
                            FilledButton.tonalIcon(
                              onPressed: busy ? null : () => _collectOrderPayment(order),
                              icon: const Icon(Icons.payments_outlined),
                              label: Text(
                                status == 'served' && widget.actor.can(PosPermission.completeOrders)
                                  ? 'Collect & Close'
                                  : 'Collect balance',
                              ),
                            ),
                          if (canCancel(order))
                            TextButton.icon(
                              onPressed: busy ? null : () async {
                                final confirmed = await showDialog<bool>(context: context,
                                  builder: (ctx) => AlertDialog(
                                    title: const Text('Cancel this order?'),
                                    content: const Text('This will cancel the order and its kitchen ticket. This action cannot be undone.'),
                                    actions: [
                                      TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Keep order')),
                                      FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Cancel order')),
                                    ],
                                  ));
                                if (confirmed == true && mounted) await _changeStatus(order, complete: false);
                              },
                              icon: const Icon(Icons.cancel_outlined), label: const Text('Cancel')),
                          if (canComplete(order))
                            FilledButton.icon(onPressed: busy ? null : () => _changeStatus(order, complete: true),
                              icon: const Icon(Icons.check_circle_outline), label: const Text('Complete')),
                          if (busy) const SizedBox(width: 18, height: 18,
                            child: CircularProgressIndicator(strokeWidth: 2)),
                        ]),
                      ]),
                    ));
                  },
                ),
              )),
    ]);
  }
}

class _RefundReasonDialog extends StatefulWidget {
  const _RefundReasonDialog({required this.amountLabel});

  final String amountLabel;

  @override
  State<_RefundReasonDialog> createState() => _RefundReasonDialogState();
}

class _RefundReasonDialogState extends State<_RefundReasonDialog> {
  final TextEditingController _reasonController = TextEditingController();

  @override
  void dispose() {
    _reasonController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final reason = _reasonController.text.trim();
    return Material(
      type: MaterialType.transparency,
      child: AlertDialog(
        title: const Text('Refund this order?'),
        content: Column(mainAxisSize: MainAxisSize.min, children: [
          Text('This records a full refund of ${widget.amountLabel}. It does not initiate a bank, UPI or card reversal.'),
          const SizedBox(height: 12),
          TextField(
            controller: _reasonController,
            autofocus: false,
            maxLength: 200,
            onChanged: (_) => setState(() {}),
            decoration: const InputDecoration(
              labelText: 'Reason for refund',
              border: OutlineInputBorder(),
            ),
          ),
        ]),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: const Text('Keep payment'),
          ),
          FilledButton(
            onPressed: reason.isEmpty
                ? null
                : () => Navigator.of(context).pop(reason),
            child: const Text('Confirm refund'),
          ),
        ],
      ),
    );
  }
}
