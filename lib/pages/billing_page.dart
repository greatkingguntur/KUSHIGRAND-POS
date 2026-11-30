import 'dart:math';

// ignore: deprecated_member_use
import 'package:flutter/material.dart';

import '../data/app_database.dart';
import '../data/auth_repository.dart';
import '../data/menu_repository.dart';
import '../data/dining_table_repository.dart';
import '../data/order_repository.dart';

class BillingPage extends StatefulWidget {
  const BillingPage({super.key, required this.actor});
  final AuthSession actor;

  @override
  State<BillingPage> createState() => _BillingPageState();
}

class _BillingPageState extends State<BillingPage> {
  final menuRepository = MenuRepository(AppDatabase.instance);
  final orderRepository = OrderRepository(AppDatabase.instance);
  final tableRepository = DiningTableRepository(AppDatabase.instance);
  List<Map<String, Object?>> availableTables = [];
  String? selectedTableId;
  final searchController = TextEditingController();
  List<MenuItem> menuItems = [];
  final Map<String, int> quantities = {};
  String orderType = 'dine_in';
  String search = '';
  bool loading = true;
  bool submitting = false;
  String? error;
  Map<String, Object?>? pendingCheckout;

  static String _key() {
    final random = Random.secure();
    return List.generate(32, (_) => random.nextInt(16).toRadixString(16)).join();
  }

  static String money(int paise) => '₹${(paise / 100).toStringAsFixed(2)}';

  @override
  void initState() {
    super.initState();
    loadMenu();
    loadTables();
    searchController.addListener(() {
      if (mounted) setState(() => search = searchController.text.trim().toLowerCase());
    });
  }

  @override
  void dispose() {
    searchController.dispose();
    super.dispose();
  }

  Future<void> loadMenu() async {
    setState(() { loading = true; error = null; });
    try {
      final items = await menuRepository.getMenuItems(availableOnly: true);
      final attempt = await orderRepository.getCheckoutAttempt();
      if (!mounted) return;
      setState(() {
        menuItems = items;
        pendingCheckout = attempt;
        if (attempt != null) {
          orderType = attempt['order_type'] as String;
          selectedTableId = attempt['table_id'] as String?;
          final savedLines = (attempt['lines'] as List<dynamic>? ?? []);
          for (final raw in savedLines) {
            final line = Map<String, dynamic>.from(raw as Map);
            quantities[line['menu_item_id'] as String] = (line['quantity_milli'] as int) ~/ 1000;
          }
        }
        loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() { error = e.toString(); loading = false; });
    }
  }

  Future<void> loadTables() async {
    try {
      final rows = await tableRepository.getAvailableTables();
      if (!mounted) return;
      setState(() {
        availableTables = rows;
        if (selectedTableId != null && !rows.any((row) => row['id'] == selectedTableId)) {
          selectedTableId = null;
        }
      });
    } catch (e) {
      if (mounted) setState(() => error = e.toString());
    }
  }

  int get subtotalPaise {
    var total = 0;
    for (final item in menuItems) {
      final quantity = quantities[item.id] ?? 0;
      total += item.pricePaise * quantity;
    }
    return total;
  }

  int get taxPaise {
    var total = 0;
    for (final item in menuItems) {
      final quantity = quantities[item.id] ?? 0;
      total += ((item.pricePaise * quantity * item.taxRateBasisPoints) + 5000) ~/ 10000;
    }
    return total;
  }

  int get totalPaise => subtotalPaise + taxPaise;
  int get itemCount => quantities.values.fold(0, (sum, quantity) => sum + quantity);

  void changeQuantity(MenuItem item, int delta) {
    setState(() {
      final next = (quantities[item.id] ?? 0) + delta;
      if (next <= 0) {
        quantities.remove(item.id);
      } else {
        quantities[item.id] = next;
      }
    });
  }

  int? _parseRupees(String value) {
    final text = value.trim();
    if (!RegExp(r'^\\d+(?:\\.\\d{1,2})?
    if (itemCount == 0 || submitting) return;
    if (pendingCheckout == null && orderType == 'dine_in' && selectedTableId == null) {
      setState(() => error = 'Select an available table for dine-in orders.');
      return;
    }

    Map<String, Object?> attempt;
    if (pendingCheckout != null) {
      attempt = pendingCheckout!;
    } else {
      final options = await _collectCheckoutOptions();
      if (options == null || !mounted) return;
      attempt = {
        'discount_paise': options['discount_paise'],
        'service_charge_paise': options['service_charge_paise'],
        'payments': options['payments'],
        'order_key': _key(),
        'payment_key': _key(),
        'order_type': orderType,
        'table_id': orderType == 'dine_in' ? selectedTableId : null,
        'lines': menuItems.where((item) => (quantities[item.id] ?? 0) > 0)
          .map((item) => {
            'menu_item_id': item.id,
            'quantity_milli': quantities[item.id]! * 1000,
          }).toList(),
      };
      // Persist before the first write to orders/payments.
      await orderRepository.saveCheckoutAttempt(attempt);
      if (!mounted) return;
      setState(() => pendingCheckout = attempt);
    }

    final messenger = ScaffoldMessenger.of(context);
    setState(() { submitting = true; error = null; });
    try {
      final lines = (attempt['lines'] as List<dynamic>).map((raw) {
        final line = Map<String, dynamic>.from(raw as Map);
        return OrderLineInput(
          menuItemId: line['menu_item_id'] as String,
          quantityMilli: line['quantity_milli'] as int,
        );
      }).toList();
      final order = await orderRepository.createOrder(
        actor: widget.actor,
        idempotencyKey: attempt['order_key'] as String,
        orderType: attempt['order_type'] as String,
        tableId: attempt['table_id'] as String?,
        lines: lines,
        discountPaise: (attempt['discount_paise'] as int?) ?? 0,
        serviceChargePaise: (attempt['service_charge_paise'] as int?) ?? 0,
      );
      final rawPayments = attempt['payments'];
      if (rawPayments is List) {
        for (final raw in rawPayments) {
          final payment = Map<String, dynamic>.from(raw as Map);
          await orderRepository.recordPayment(
            actor: widget.actor,
            orderId: order.id,
            idempotencyKey: payment['key'] as String,
            method: payment['method'] as String,
            amountPaise: payment['amount_paise'] as int,
            referenceNumber: (payment['reference_number'] as String?)?.trim().isEmpty ?? true
              ? null : payment['reference_number'] as String,
          );
        }
      } else {
        // Resume checkout attempts saved by earlier app versions.
        await orderRepository.recordPayment(
          actor: widget.actor, orderId: order.id,
          idempotencyKey: attempt['payment_key'] as String,
          method: attempt['method'] as String,
          amountPaise: order.totalPaise,
        );
      }
      await orderRepository.completeCheckoutAttempt();
      if (!mounted) return;
      setState(() {
        quantities.clear();
        submitting = false;
        selectedTableId = null;
        pendingCheckout = null;
      });
      await loadTables();
      messenger.showSnackBar(
        SnackBar(content: Text('Order ${order.orderNumber} placed and payment recorded.')),
      );
    } catch (e) {
      if (!mounted) return;
      setState(() { error = e.toString(); submitting = false; });
    }
  }

  @override
  Widget build(BuildContext context) {
    final visibleItems = menuItems.where((item) => item.name.toLowerCase().contains(search)).toList();
    return LayoutBuilder(builder: (context, constraints) {
      final wide = constraints.maxWidth >= 850;
      final menu = Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        TextField(
          controller: searchController,
          decoration: const InputDecoration(
            prefixIcon: Icon(Icons.search), hintText: 'Search menu items',
            border: OutlineInputBorder(),
          ),
        ),
        const SizedBox(height: 12),
        Expanded(child: loading
          ? const Center(child: CircularProgressIndicator())
          : error != null && menuItems.isEmpty
            ? Center(child: Text(error!))
            : visibleItems.isEmpty
              ? const Center(child: Text('No available menu items match your search.'))
              : ListView.separated(
                  itemCount: visibleItems.length,
                  separatorBuilder: (_, __) => const Divider(height: 1),
                  itemBuilder: (context, index) {
                    final item = visibleItems[index];
                    final quantity = quantities[item.id] ?? 0;
                    return ListTile(
                      contentPadding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                      leading: Icon(item.isVegetarian ? Icons.eco_outlined : Icons.restaurant,
                        color: item.isVegetarian ? Colors.green : Colors.deepOrange),
                      title: Text(item.name, maxLines: 2, overflow: TextOverflow.ellipsis),
                      subtitle: Text('${money(item.pricePaise)} • GST ${item.taxRateBasisPoints / 100}%'),
                      trailing: quantity == 0
                        ? IconButton.filledTonal(
                            tooltip: 'Add ${item.name}',
                            onPressed: () => changeQuantity(item, 1),
                            icon: const Icon(Icons.add))
                        : Row(mainAxisSize: MainAxisSize.min, children: [
                            IconButton(onPressed: () => changeQuantity(item, -1), icon: const Icon(Icons.remove_circle_outline)),
                            Text('$quantity', style: const TextStyle(fontWeight: FontWeight.bold)),
                            IconButton(onPressed: () => changeQuantity(item, 1), icon: const Icon(Icons.add_circle_outline)),
                          ]),
                    );
                  },
                )),
      ]);

      final cart = Card(
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Text(pendingCheckout == null ? 'Current bill' : 'Pending checkout — retry safely', style: Theme.of(context).textTheme.titleLarge?.copyWith(fontWeight: FontWeight.bold)),
            const SizedBox(height: 12),
            DropdownButtonFormField<String>(
              initialValue: orderType,
              decoration: const InputDecoration(labelText: 'Order type', border: OutlineInputBorder()),
              items: const [
                DropdownMenuItem(value: 'dine_in', child: Text('Dine in')),
                DropdownMenuItem(value: 'takeaway', child: Text('Takeaway')),
                DropdownMenuItem(value: 'delivery', child: Text('Delivery')),
              ],
              onChanged: submitting || pendingCheckout != null ? null : (value) { if (value != null) setState(() => orderType = value); },
            ),
            const SizedBox(height: 12),
            Expanded(child: quantities.isEmpty
              ? const Center(child: Text('Add items to start a bill.'))
              : ListView(children: menuItems.where((item) => (quantities[item.id] ?? 0) > 0).map((item) {
                  final quantity = quantities[item.id]!;
                  return Padding(
                    padding: const EdgeInsets.symmetric(vertical: 7),
                    child: Row(children: [
                      Expanded(child: Text('${item.name}\n$quantity × ${money(item.pricePaise)}',
                        maxLines: 2, overflow: TextOverflow.ellipsis)),
                      Text(money(item.pricePaise * quantity)),
                    ]),
                  );
                }).toList())),
            const Divider(),
            _totalRow('Subtotal', subtotalPaise),
            const SizedBox(height: 6),
            _totalRow('GST', taxPaise),
            const Divider(),
            _totalRow('Total', totalPaise, bold: true),
            if (error != null) Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Text(error!, style: TextStyle(color: Theme.of(context).colorScheme.error)),
            ),
            const SizedBox(height: 12),
            FilledButton.icon(
              onPressed: itemCount == 0 || submitting ? null : checkout,
              icon: submitting
                ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))
                : const Icon(Icons.payment),
              label: Text(submitting ? 'Processing…' : pendingCheckout != null ? 'Retry saved checkout' : 'Place order & collect payment'),
            ),
          ]),
        ),
      );

      return Padding(
        padding: const EdgeInsets.all(16),
        child: wide
          ? Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              Expanded(flex: 3, child: menu),
              const SizedBox(width: 16),
              SizedBox(width: 360, child: cart),
            ])
          : Column(children: [
              Expanded(flex: 3, child: menu),
              const SizedBox(height: 12),
              Expanded(flex: 2, child: cart),
            ]),
      );
    });
  }

  Widget _totalRow(String label, int amount, {bool bold = false}) => Row(
    mainAxisAlignment: MainAxisAlignment.spaceBetween,
    children: [
      Text(label, style: TextStyle(fontWeight: bold ? FontWeight.bold : FontWeight.normal)),
      Text(money(amount), style: TextStyle(fontWeight: bold ? FontWeight.bold : FontWeight.normal,
        fontSize: bold ? 18 : 14)),
    ],
  );
}
).hasMatch(text)) return null;
    final parts = text.split('.');
    final rupees = int.tryParse(parts[0]);
    if (rupees == null) return null;
    final paise = parts.length == 1 ? 0 : int.parse((parts[1] + '00').substring(0, 2));
    if (rupees > 90000000000000) return null;
    return rupees * 100 + paise;
  }

  Future<Map<String, Object?>?> _collectCheckoutOptions() async {
    final discount = TextEditingController(text: '0');
    final service = TextEditingController(text: '0');
    final cash = TextEditingController();
    final upi = TextEditingController();
    final card = TextEditingController();
    final upiRef = TextEditingController();
    final cardRef = TextEditingController();
    String? validation;
    final result = await showDialog<Map<String, Object?>>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(builder: (context, refreshDialog) {
        final d = _parseRupees(discount.text);
        final s = _parseRupees(service.text);
        final due = d == null || s == null || d > subtotalPaise ? null :
          subtotalPaise - d + (subtotalPaise == 0 ? 0 : ((taxPaise * (subtotalPaise - d) + subtotalPaise ~/ 2) ~/ subtotalPaise)) + s;
        return AlertDialog(
          title: const Text('Billing adjustments & payment'),
          content: SizedBox(width: 440, child: SingleChildScrollView(child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(controller: discount, keyboardType: const TextInputType.numberWithOptions(decimal: true),
                decoration: const InputDecoration(labelText: 'Discount (₹)', helperText: 'Fixed amount in rupees')),
              TextField(controller: service, keyboardType: const TextInputType.numberWithOptions(decimal: true),
                decoration: const InputDecoration(labelText: 'Service charge (₹)', helperText: 'Fixed amount in rupees')),
              const Divider(height: 24),
              if (due != null) Text('Amount due: ${money(due)}',
                style: Theme.of(context).textTheme.titleMedium),
              TextField(controller: cash, keyboardType: const TextInputType.numberWithOptions(decimal: true),
                decoration: const InputDecoration(labelText: 'Cash received (₹)')),
              TextField(controller: upi, keyboardType: const TextInputType.numberWithOptions(decimal: true),
                decoration: const InputDecoration(labelText: 'UPI received (₹)')),
              TextField(controller: upiRef, decoration: const InputDecoration(labelText: 'UPI reference (optional)')),
              TextField(controller: card, keyboardType: const TextInputType.numberWithOptions(decimal: true),
                decoration: const InputDecoration(labelText: 'Card received (₹)')),
              TextField(controller: cardRef, decoration: const InputDecoration(labelText: 'Card reference (optional)')),
              if (validation != null) Padding(padding: const EdgeInsets.only(top: 8),
                child: Text(validation!, style: TextStyle(color: Theme.of(context).colorScheme.error))),
            ],
          ))),
          actions: [
            TextButton(onPressed: () => Navigator.pop(dialogContext), child: const Text('Cancel')),
            FilledButton(onPressed: () {
              final discountPaise = _parseRupees(discount.text);
              final servicePaise = _parseRupees(service.text);
              final cashPaise = cash.text.trim().isEmpty ? 0 : _parseRupees(cash.text);
              final upiPaise = upi.text.trim().isEmpty ? 0 : _parseRupees(upi.text);
              final cardPaise = card.text.trim().isEmpty ? 0 : _parseRupees(card.text);
              if (discountPaise == null || servicePaise == null ||
                  cashPaise == null || upiPaise == null || cardPaise == null) {
                refreshDialog(() => validation = 'Enter valid rupee amounts with up to two decimal places.');
                return;
              }
              if (discountPaise > subtotalPaise) {
                refreshDialog(() => validation = 'Discount cannot exceed subtotal.');
                return;
              }
              final taxAfterDiscount = subtotalPaise == 0 ? 0 :
                (taxPaise * (subtotalPaise - discountPaise) + subtotalPaise ~/ 2) ~/ subtotalPaise;
              final dueAmount = subtotalPaise - discountPaise + taxAfterDiscount + servicePaise;
              final legs = <Map<String, Object?>>[];
              if (cashPaise > 0) legs.add({'key': _key(), 'method': 'cash', 'amount_paise': cashPaise});
              if (upiPaise > 0) legs.add({'key': _key(), 'method': 'upi', 'amount_paise': upiPaise,
                'reference_number': upiRef.text.trim()});
              if (cardPaise > 0) legs.add({'key': _key(), 'method': 'card', 'amount_paise': cardPaise,
                'reference_number': cardRef.text.trim()});
              final received = cashPaise + upiPaise + cardPaise;
              if (received <= 0) {
                refreshDialog(() => validation = 'Enter at least one payment amount. You can leave a balance outstanding.');
                return;
              }
              if (received > dueAmount) {
                refreshDialog(() => validation = 'Payments exceed the adjusted bill total.');
                return;
              }
              Navigator.pop(dialogContext, {'discount_paise': discountPaise,
                'service_charge_paise': servicePaise, 'payments': legs});
            }, child: const Text('Continue')),
          ],
        );
      }),
    );
    discount.dispose(); service.dispose(); cash.dispose(); upi.dispose(); card.dispose();
    upiRef.dispose(); cardRef.dispose();
    return result;
  }

  Future<void> checkout() async {
    if (itemCount == 0 || submitting) return;
    if (pendingCheckout == null && orderType == 'dine_in' && selectedTableId == null) {
      setState(() => error = 'Select an available table for dine-in orders.');
      return;
    }

    Map<String, Object?> attempt;
    if (pendingCheckout != null) {
      attempt = pendingCheckout!;
    } else {
      final method = await showDialog<String>(
        context: context,
        builder: (context) => SimpleDialog(
          title: const Text('Collect payment'),
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(24, 0, 24, 12),
              child: Text('Amount due: ${money(totalPaise)}',
                style: Theme.of(context).textTheme.titleLarge?.copyWith(fontWeight: FontWeight.bold)),
            ),
            for (final option in const [
              ('cash', 'Cash', Icons.payments_outlined),
              ('upi', 'UPI', Icons.qr_code_2),
              ('card', 'Card', Icons.credit_card),
              ('other', 'Other', Icons.more_horiz),
            ])
              SimpleDialogOption(
                onPressed: () => Navigator.pop(context, option.$1),
                child: Row(children: [
                  Icon(option.$3), const SizedBox(width: 12), Text(option.$2),
                ]),
              ),
          ],
        ),
      );
      if (method == null || !mounted) return;
      attempt = {
        'order_key': _key(),
        'payment_key': _key(),
        'order_type': orderType,
        'table_id': orderType == 'dine_in' ? selectedTableId : null,
        'method': method,
        'lines': menuItems.where((item) => (quantities[item.id] ?? 0) > 0)
          .map((item) => {
            'menu_item_id': item.id,
            'quantity_milli': quantities[item.id]! * 1000,
          }).toList(),
      };
      // Persist before the first write to orders/payments.
      await orderRepository.saveCheckoutAttempt(attempt);
      if (!mounted) return;
      setState(() => pendingCheckout = attempt);
    }

    final messenger = ScaffoldMessenger.of(context);
    setState(() { submitting = true; error = null; });
    try {
      final lines = (attempt['lines'] as List<dynamic>).map((raw) {
        final line = Map<String, dynamic>.from(raw as Map);
        return OrderLineInput(
          menuItemId: line['menu_item_id'] as String,
          quantityMilli: line['quantity_milli'] as int,
        );
      }).toList();
      final order = await orderRepository.createOrder(
        actor: widget.actor,
        idempotencyKey: attempt['order_key'] as String,
        orderType: attempt['order_type'] as String,
        tableId: attempt['table_id'] as String?,
        lines: lines,
      );
      await orderRepository.recordPayment(
        actor: widget.actor,
        orderId: order.id,
        idempotencyKey: attempt['payment_key'] as String,
        method: attempt['method'] as String,
        amountPaise: order.totalPaise,
      );
      await orderRepository.completeCheckoutAttempt();
      if (!mounted) return;
      setState(() {
        quantities.clear();
        submitting = false;
        selectedTableId = null;
        pendingCheckout = null;
      });
      await loadTables();
      messenger.showSnackBar(
        SnackBar(content: Text('Order ${order.orderNumber} placed and payment recorded.')),
      );
    } catch (e) {
      if (!mounted) return;
      setState(() { error = e.toString(); submitting = false; });
    }
  }

  @override
  Widget build(BuildContext context) {
    final visibleItems = menuItems.where((item) => item.name.toLowerCase().contains(search)).toList();
    return LayoutBuilder(builder: (context, constraints) {
      final wide = constraints.maxWidth >= 850;
      final menu = Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        TextField(
          controller: searchController,
          decoration: const InputDecoration(
            prefixIcon: Icon(Icons.search), hintText: 'Search menu items',
            border: OutlineInputBorder(),
          ),
        ),
        const SizedBox(height: 12),
        Expanded(child: loading
          ? const Center(child: CircularProgressIndicator())
          : error != null && menuItems.isEmpty
            ? Center(child: Text(error!))
            : visibleItems.isEmpty
              ? const Center(child: Text('No available menu items match your search.'))
              : ListView.separated(
                  itemCount: visibleItems.length,
                  separatorBuilder: (_, __) => const Divider(height: 1),
                  itemBuilder: (context, index) {
                    final item = visibleItems[index];
                    final quantity = quantities[item.id] ?? 0;
                    return ListTile(
                      contentPadding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                      leading: Icon(item.isVegetarian ? Icons.eco_outlined : Icons.restaurant,
                        color: item.isVegetarian ? Colors.green : Colors.deepOrange),
                      title: Text(item.name, maxLines: 2, overflow: TextOverflow.ellipsis),
                      subtitle: Text('${money(item.pricePaise)} • GST ${item.taxRateBasisPoints / 100}%'),
                      trailing: quantity == 0
                        ? IconButton.filledTonal(
                            tooltip: 'Add ${item.name}',
                            onPressed: () => changeQuantity(item, 1),
                            icon: const Icon(Icons.add))
                        : Row(mainAxisSize: MainAxisSize.min, children: [
                            IconButton(onPressed: () => changeQuantity(item, -1), icon: const Icon(Icons.remove_circle_outline)),
                            Text('$quantity', style: const TextStyle(fontWeight: FontWeight.bold)),
                            IconButton(onPressed: () => changeQuantity(item, 1), icon: const Icon(Icons.add_circle_outline)),
                          ]),
                    );
                  },
                )),
      ]);

      final cart = Card(
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Text(pendingCheckout == null ? 'Current bill' : 'Pending checkout — retry safely', style: Theme.of(context).textTheme.titleLarge?.copyWith(fontWeight: FontWeight.bold)),
            const SizedBox(height: 12),
            DropdownButtonFormField<String>(
              initialValue: orderType,
              decoration: const InputDecoration(labelText: 'Order type', border: OutlineInputBorder()),
              items: const [
                DropdownMenuItem(value: 'dine_in', child: Text('Dine in')),
                DropdownMenuItem(value: 'takeaway', child: Text('Takeaway')),
                DropdownMenuItem(value: 'delivery', child: Text('Delivery')),
              ],
              onChanged: submitting || pendingCheckout != null ? null : (value) { if (value != null) setState(() => orderType = value); },
            ),
            const SizedBox(height: 12),
            Expanded(child: quantities.isEmpty
              ? const Center(child: Text('Add items to start a bill.'))
              : ListView(children: menuItems.where((item) => (quantities[item.id] ?? 0) > 0).map((item) {
                  final quantity = quantities[item.id]!;
                  return Padding(
                    padding: const EdgeInsets.symmetric(vertical: 7),
                    child: Row(children: [
                      Expanded(child: Text('${item.name}\n$quantity × ${money(item.pricePaise)}',
                        maxLines: 2, overflow: TextOverflow.ellipsis)),
                      Text(money(item.pricePaise * quantity)),
                    ]),
                  );
                }).toList())),
            const Divider(),
            _totalRow('Subtotal', subtotalPaise),
            const SizedBox(height: 6),
            _totalRow('GST', taxPaise),
            const Divider(),
            _totalRow('Total', totalPaise, bold: true),
            if (error != null) Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Text(error!, style: TextStyle(color: Theme.of(context).colorScheme.error)),
            ),
            const SizedBox(height: 12),
            FilledButton.icon(
              onPressed: itemCount == 0 || submitting ? null : checkout,
              icon: submitting
                ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))
                : const Icon(Icons.payment),
              label: Text(submitting ? 'Processing…' : pendingCheckout != null ? 'Retry saved checkout' : 'Place order & collect payment'),
            ),
          ]),
        ),
      );

      return Padding(
        padding: const EdgeInsets.all(16),
        child: wide
          ? Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              Expanded(flex: 3, child: menu),
              const SizedBox(width: 16),
              SizedBox(width: 360, child: cart),
            ])
          : Column(children: [
              Expanded(flex: 3, child: menu),
              const SizedBox(height: 12),
              Expanded(flex: 2, child: cart),
            ]),
      );
    });
  }

  Widget _totalRow(String label, int amount, {bool bold = false}) => Row(
    mainAxisAlignment: MainAxisAlignment.spaceBetween,
    children: [
      Text(label, style: TextStyle(fontWeight: bold ? FontWeight.bold : FontWeight.normal)),
      Text(money(amount), style: TextStyle(fontWeight: bold ? FontWeight.bold : FontWeight.normal,
        fontSize: bold ? 18 : 14)),
    ],
  );
}
