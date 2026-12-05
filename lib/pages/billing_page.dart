// ignore_for_file: prefer_interpolation_to_compose_strings, curly_braces_in_flow_control_structures
import 'dart:math';

// ignore: deprecated_member_use
import 'package:flutter/material.dart';

import '../widgets/pos_responsive.dart';

import '../data/app_database.dart';
import '../data/auth_repository.dart';
import '../data/menu_repository.dart';
import '../data/menu_customization_repository.dart';
import '../data/dining_table_repository.dart';
import '../data/order_repository.dart';
import '../data/restaurant_profile_repository.dart';
import '../services/terminal_sync_runtime.dart';
import '../services/razorpay_payment_gateway.dart';

int? calculateBillingCartTaxPaise({
  required List<int> lineBaseAmountsPaise,
  required int gstRateBasisPoints,
  required bool taxInclusive,
}) {
  if (gstRateBasisPoints < 0 || lineBaseAmountsPaise.any((amount) => amount < 0)) {
    return null;
  }
  return lineBaseAmountsPaise.fold<int>(0, (total, amount) {
    final denominator = taxInclusive ? 10000 + gstRateBasisPoints : 10000;
    final numerator = amount * gstRateBasisPoints;
    return total + (numerator + denominator ~/ 2) ~/ denominator;
  });
}

/// Computes the amount due in the checkout dialog using the same inclusive
/// versus exclusive tax treatment as order creation.
int? calculateBillingCheckoutDuePaise({
  required int subtotalPaise,
  required int taxPaise,
  required int discountPaise,
  required int serviceChargePaise,
  required bool taxInclusive,
  required int gstRateBasisPoints,
}) {
  if (subtotalPaise < 0 || taxPaise < 0 || discountPaise < 0 ||
      serviceChargePaise < 0 || discountPaise > subtotalPaise ||
      gstRateBasisPoints < 0) {
    return null;
  }
  final taxableAfterDiscount = subtotalPaise - discountPaise;
  final adjustedTax = taxableAfterDiscount == 0
      ? 0
      : taxInclusive
          ? (taxableAfterDiscount * gstRateBasisPoints +
                  (10000 + gstRateBasisPoints) ~/ 2) ~/
              (10000 + gstRateBasisPoints)
          : (taxPaise * taxableAfterDiscount + subtotalPaise ~/ 2) ~/
              subtotalPaise;
  return subtotalPaise - discountPaise +
      (taxInclusive ? 0 : adjustedTax) + serviceChargePaise;
}

class BillingPage extends StatefulWidget {
  const BillingPage({super.key, required this.actor, this.initialTableId, this.refreshToken = 0});
  final AuthSession actor;
  final String? initialTableId;
  final int refreshToken;

  @override
  State<BillingPage> createState() => _BillingPageState();
}

class _CustomizeBillingItemDialog extends StatefulWidget {
  const _CustomizeBillingItemDialog({required this.item, required this.groups, required this.optionsByGroup});
  final MenuItem item;
  final List<MenuModifierGroup> groups;
  final Map<String, List<MenuModifierOption>> optionsByGroup;
  @override
  State<_CustomizeBillingItemDialog> createState() => _CustomizeBillingItemDialogState();
}

class _CustomizeBillingItemDialogState extends State<_CustomizeBillingItemDialog> {
  final Map<String, List<MenuModifierOption>> selected = {};
  String? validation;
  @override
  void initState() {
    super.initState();
    for (final group in widget.groups) { selected[group.id] = []; }
  }
  void _submit() {
    for (final group in widget.groups) {
      final count = selected[group.id]!.length;
      if (count < group.selectionMin || count > group.selectionMax) {
        setState(() => validation = '${group.name}: select ${group.selectionMin}–${group.selectionMax} option(s).');
        return;
      }
    }
    Navigator.of(context).pop({
      'ids': selected.values.expand((values) => values).map((option) => option.id).toList(),
      'names': selected.values.expand((values) => values).map((option) => option.name).toList(),
      'price': selected.values.expand((values) => values).fold<int>(0, (sum, option) => sum + option.priceDeltaPaise),
    });
  }
  @override
  Widget build(BuildContext context) => AlertDialog(
    title: Text('Customize ${widget.item.name}'),
    content: SizedBox(width: PosResponsive.dialogWidth(context, maxWidth: 460),
      child: SingleChildScrollView(child: Column(
        mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          for (final group in widget.groups) ...[
            Text(group.name, style: Theme.of(context).textTheme.titleSmall),
            Text(group.selectionMin == group.selectionMax ? 'Select ${group.selectionMin}' : 'Select ${group.selectionMin}–${group.selectionMax}'),
            Column(children: (widget.optionsByGroup[group.id] ?? const <MenuModifierOption>[]).map((option) {
              final chosen = selected[group.id]!.any((entry) => entry.id == option.id);
              return CheckboxListTile(
                dense: true, contentPadding: EdgeInsets.zero, title: Text(option.name),
                subtitle: Text(option.priceDeltaPaise == 0 ? 'No extra charge' : '+${'₹' + (option.priceDeltaPaise / 100).toStringAsFixed(2)}'),
                value: chosen,
                onChanged: (value) => setState(() {
                  if (value == true) {
                    if (selected[group.id]!.length < group.selectionMax) selected[group.id]!.add(option);
                  } else { selected[group.id]!.removeWhere((entry) => entry.id == option.id); }
                }),
              );
            }).toList()),
            const Divider(),
          ],

          if (validation != null) Text(validation!, style: TextStyle(color: Theme.of(context).colorScheme.error)),
        ],
      ))),
    actions: [
      TextButton(onPressed: () => Navigator.of(context).pop(), child: const Text('Cancel')),
      FilledButton(onPressed: _submit, child: const Text('Add to bill')),
    ],
  );
}

class _BillingCartLine {
  _BillingCartLine({
    required this.id,
    required this.item,
    required this.quantity,
    required this.modifierOptionIds,
    required this.instruction,
    required this.modifierPricePaise,
    this.modifierNames = const [],
  });

  final String id;
  final MenuItem item;
  int quantity;
  final List<String> modifierOptionIds;
  String instruction;
  final int modifierPricePaise;
  final List<String> modifierNames;
}

class _BillingPageState extends State<BillingPage> {
  final menuRepository = MenuRepository(AppDatabase.instance);
  final orderRepository = OrderRepository(AppDatabase.instance);
  final profileRepository = RestaurantProfileRepository(AppDatabase.instance);
  String gstTreatment = 'not_registered';
  String gstSupplyType = 'intra_state';
  String taxMode = 'exclusive';
  final customizationRepository = MenuCustomizationRepository(AppDatabase.instance);
  final tableRepository = DiningTableRepository(AppDatabase.instance);
  List<Map<String, Object?>> availableTables = [];
  String? selectedTableId;
  final searchController = TextEditingController();
  List<MenuItem> menuItems = [];
  List<MenuCategory> categories = [];
  String? selectedCategoryId;
  final List<_BillingCartLine> cartLines = [];
  String orderType = 'dine_in';
  String search = '';
  bool loading = true;
  bool submitting = false;
  int mobilePane = 0; // 0 = menu/order entry, 1 = current order/payment
  String? error;
  Map<String, Object?>? pendingCheckout;
  bool _syncWasBusy = false;
  RazorpayPaymentGateway? _razorpayGateway;

  RazorpayPaymentGateway get _onlinePaymentGateway =>
      _razorpayGateway ??= RazorpayPaymentGateway();

  void _onTerminalSyncChanged() {
    final sync = TerminalSyncRuntime.instance;
    if (_syncWasBusy && !sync.isBusy && sync.isPaired) {
      // Apply the just-downloaded catalogue without blanking the active bill.
      loadMenu(showLoading: false, restoreCheckout: false);
    }
    _syncWasBusy = sync.isBusy;
  }

  static String _key() {
    final random = Random.secure();
    return List.generate(32, (_) => random.nextInt(16).toRadixString(16)).join();
  }

  bool get canViewBillAmounts => widget.actor.can(PosPermission.viewBillAmounts) || widget.actor.can(PosPermission.viewSalesAmounts) || widget.actor.can(PosPermission.collectPayments);

  static String money(int paise) => '₹${(paise / 100).toStringAsFixed(2)}';

  @override
  void initState() {
    super.initState();
    selectedTableId = widget.initialTableId;
    _syncWasBusy = TerminalSyncRuntime.instance.isBusy;
    TerminalSyncRuntime.instance.addListener(_onTerminalSyncChanged);
    loadMenu();
    loadTables();
    loadGstSettings();
    searchController.addListener(() {
      if (mounted) setState(() => search = searchController.text.trim().toLowerCase());
    });
  }

  @override
  void didUpdateWidget(covariant BillingPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.refreshToken != widget.refreshToken) {
      loadMenu(showLoading: false, restoreCheckout: false);
    }
  }

  @override
  void dispose() {
    TerminalSyncRuntime.instance.removeListener(_onTerminalSyncChanged);
    searchController.dispose();
    _razorpayGateway?.dispose();
    super.dispose();
  }

  Future<void> loadMenu({
    bool showLoading = true,
    bool restoreCheckout = true,
  }) async {
    if (showLoading && mounted) {
      setState(() { loading = true; error = null; });
    }
    try {
      final items = await menuRepository.getMenuItems(actor: widget.actor, availableOnly: true);
      final loadedCategories = await menuRepository.getCategories(actor: widget.actor, activeOnly: true);
      final attempt = restoreCheckout
          ? await orderRepository.getCheckoutAttempt()
          : pendingCheckout;
      final restoredLines = <_BillingCartLine>[];
      if (restoreCheckout && attempt != null) {
        for (final raw in (attempt['lines'] as List<dynamic>? ?? const [])) {
          final saved = Map<String, dynamic>.from(raw as Map);
          final item = items.where((entry) => entry.id == saved['menu_item_id']).firstOrNull;
          if (item == null) continue;
          final optionIds = List<String>.from(saved['modifier_option_ids'] as List? ?? const []);
          final modifierPrice = await customizationRepository.getOptionPriceTotal(actor: widget.actor, optionIds: optionIds);
          _addOrIncrementCartLine(restoredLines, _BillingCartLine(
            id: _key(),
            item: item,
            quantity: ((saved['quantity_milli'] as int) / 1000).ceil(),
            modifierOptionIds: optionIds,
            instruction: saved['notes'] as String? ?? '',
            modifierPricePaise: modifierPrice,
          ));
        }
      }
      if (!mounted) return;
      setState(() {
        menuItems = items;
        categories = loadedCategories;
        if (selectedCategoryId != null && !loadedCategories.any((category) => category.id == selectedCategoryId)) selectedCategoryId = null;
        if (restoreCheckout) {
          pendingCheckout = attempt;
          // Only a persisted checkout replaces the in-memory cart.
          if (attempt != null) {
            cartLines
              ..clear()
              ..addAll(restoredLines);
          }
        }
        if (restoreCheckout && attempt != null) {
          orderType = attempt['order_type'] as String;
          selectedTableId = attempt['table_id'] as String?;
        }
        loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() { error = e.toString(); loading = false; });
    }
  }

  Future<void> loadGstSettings() async {
    try {
      final profile = await profileRepository.getProfile(actor: widget.actor);
      if (!mounted) return;
      setState(() {
        gstTreatment = profile['gst_treatment'] as String? ?? 'not_registered';
        gstSupplyType = profile['gst_supply_type'] as String? ?? 'intra_state';
        taxMode = profile['tax_mode'] as String? ?? 'exclusive';
      });
    } catch (e) {
      if (mounted) setState(() => error = 'Could not load GST settings: $e');
    }
  }

  int get gstRateBasisPoints => switch (gstTreatment) {
    'restaurant_5' => 500,
    'specified_premises_18' => 1800,
    _ => 0,
  };

  Future<void> loadTables() async {
    try {
      final rows = await tableRepository.getAvailableTables(actor: widget.actor);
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

  int get subtotalPaise => cartLines.fold<int>(
      0, (total, line) => total + (line.item.pricePaise + line.modifierPricePaise) * line.quantity);

  int get taxPaise => calculateBillingCartTaxPaise(
        lineBaseAmountsPaise: cartLines.map((line) =>
          (line.item.pricePaise + line.modifierPricePaise) * line.quantity).toList(),
        gstRateBasisPoints: gstRateBasisPoints,
        taxInclusive: taxMode == 'inclusive',
      ) ?? 0;
  int get cgstPaise => gstSupplyType == 'intra_state' ? taxPaise ~/ 2 : 0;
  int get sgstPaise => gstSupplyType == 'intra_state' ? taxPaise - cgstPaise : 0;
  int get igstPaise => gstSupplyType == 'inter_state' ? taxPaise : 0;

  // Keep identical menu selections on one cart line. Different modifier
  // selections or preparation instructions remain separate lines so the
  // kitchen receives the correct preparation details.
  void _addOrIncrementCartLine(List<_BillingCartLine> lines, _BillingCartLine incoming) {
    final incomingOptions = incoming.modifierOptionIds.toSet();
    final existing = lines.where((line) =>
      line.item.id == incoming.item.id &&
      line.modifierPricePaise == incoming.modifierPricePaise &&
      line.instruction.trim() == incoming.instruction.trim() &&
      line.modifierOptionIds.length == incoming.modifierOptionIds.length &&
      line.modifierOptionIds.toSet().containsAll(incomingOptions)
    ).firstOrNull;
    if (existing == null) {
      lines.add(incoming);
    } else {
      existing.quantity += incoming.quantity;
    }
  }

  Future<void> addCustomizedItem(MenuItem item) async {
    final groups = await customizationRepository.getGroups(actor: widget.actor, menuItemId: item.id, activeOnly: true);
    if (!mounted) return;

    // Items without required modifier groups are added immediately. Servers
    // can add preparation notes later from the small note button on the cart line.
    if (groups.isEmpty) {
      setState(() {
        _addOrIncrementCartLine(cartLines, _BillingCartLine(
          id: _key(), item: item, quantity: 1,
          modifierOptionIds: const [], instruction: '',
          modifierPricePaise: 0, modifierNames: const [],
        ));
      });
      return;
    }

    final optionsByGroup = <String, List<MenuModifierOption>>{};
    for (final group in groups) {
      optionsByGroup[group.id] = await customizationRepository.getOptions(
        actor: widget.actor, groupId: group.id, availableOnly: true,
      );
      if (!mounted) return;
    }

    final result = await showDialog<Map<String, Object?>?>(
      context: context,
      builder: (_) => _CustomizeBillingItemDialog(
        item: item, groups: groups, optionsByGroup: optionsByGroup,
      ),
    );
    if (result == null || !mounted) return;
    setState(() {
      _addOrIncrementCartLine(cartLines, _BillingCartLine(
        id: _key(), item: item, quantity: 1,
        modifierOptionIds: List<String>.from(result['ids'] as List),
        instruction: '',
        modifierPricePaise: result['price'] as int,
        modifierNames: List<String>.from(result['names'] as List),
      ));
    });
  }

  Future<void> _editLineInstructions(_BillingCartLine line) async {
    if (widget.actor.user.role != 'server' || submitting || pendingCheckout != null) return;
    final controller = TextEditingController(text: line.instruction);
    try {
      final result = await showDialog<String?>(
        context: context,
        builder: (dialogContext) => AlertDialog(
          title: Text('Instructions – ${line.item.name}'),
          content: TextField(
            controller: controller,
            autofocus: true,
            maxLength: 160,
            textCapitalization: TextCapitalization.sentences,
            decoration: const InputDecoration(
              hintText: 'Less spicy, no onion, well done…',
              labelText: 'Preparation instructions',
              border: OutlineInputBorder(),
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(null),
              child: const Text('Cancel'),
            ),
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(''),
              child: const Text('Clear'),
            ),
            FilledButton(
              onPressed: () => Navigator.of(dialogContext).pop(controller.text.trim()),
              child: const Text('Save'),
            ),
          ],
        ),
      );
      if (result != null && mounted) {
        setState(() => line.instruction = result);
      }
    } finally {
      controller.dispose();
    }
  }

  int get totalPaise => subtotalPaise + (taxMode == 'exclusive' ? taxPaise : 0);
  int get itemCount => cartLines.fold<int>(0, (sum, line) => sum + line.quantity);
  int quantityFor(MenuItem item) => cartLines
      .where((line) => line.item.id == item.id)
      .fold<int>(0, (sum, line) => sum + line.quantity);

  void changeQuantity(MenuItem item, int delta) {
    setState(() {
      final matches = cartLines.where((line) => line.item.id == item.id).toList();
      if (matches.isEmpty) return;
      final line = matches.last;
      line.quantity += delta;
      if (line.quantity <= 0) cartLines.remove(line);
    });
  }



  Future<Map<String, Object?>?> _collectCheckoutOptions() {
    return showDialog<Map<String, Object?>>(
      context: context,
      builder: (_) => _CheckoutOptionsDialog(
        subtotalPaise: subtotalPaise,
        taxPaise: taxPaise,
        taxInclusive: taxMode == 'inclusive',
        gstRateBasisPoints: gstRateBasisPoints,
      ),
    );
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
      // Dine-in is pay-later: save and send the order to the kitchen without
      // opening the payment dialog or recording a payment at order placement.
      final options = orderType == 'dine_in' ||
              !widget.actor.can(PosPermission.collectPayments)
          ? <String, Object?>{
              'discount_paise': 0,
              'service_charge_paise': 0,
              'payments': <Map<String, Object?>>[],
            }
          : await _collectCheckoutOptions();
      if (options == null || !mounted) return;
      attempt = {
        'order_key': _key(),
        'payment_key': _key(),
        'discount_paise': options['discount_paise'],
        'service_charge_paise': options['service_charge_paise'],
        'payments': options['payments'],
        'order_type': orderType,
        'table_id': orderType == 'dine_in' ? selectedTableId : null,
        'lines': cartLines.map((line) => {
          'menu_item_id': line.item.id,
          'quantity_milli': line.quantity * 1000,
          'modifier_option_ids': line.modifierOptionIds,
          'notes': line.instruction,
        }).toList(),
      };
      // Persist before the first write to orders/payments. Surface storage
      // failures in the bill instead of leaving the checkout button unresponsive.
      try {
        await orderRepository.saveCheckoutAttempt(attempt);
      } catch (e) {
        if (mounted) setState(() => error = 'Could not save checkout safely: $e');
        return;
      }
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
          selectedModifierOptionIds: List<String>.from(line['modifier_option_ids'] as List? ?? const []),
          notes: line['notes'] as String?,
        );
      }).toList();
      final rawPayments = attempt['payments'];
      final paymentLegs = rawPayments is List
          ? rawPayments.map((raw) => Map<String, dynamic>.from(raw as Map)).toList()
          : <Map<String, dynamic>>[];
      if (paymentLegs.any((payment) => payment['provider'] == 'razorpay')) {
        // Fail before creating the local order if this terminal is not cloud-paired
        // or its payment configuration is missing.
        await _onlinePaymentGateway.ensureReady();
      }
      final order = await orderRepository.createOrder(
        actor: widget.actor,
        idempotencyKey: attempt['order_key'] as String,
        orderType: attempt['order_type'] as String,
        tableId: attempt['table_id'] as String?,
        lines: lines,
        discountPaise: (attempt['discount_paise'] as int?) ?? 0,
        serviceChargePaise: (attempt['service_charge_paise'] as int?) ?? 0,
      );
      if (rawPayments is List) {
        for (final payment in paymentLegs) {
          final provider = payment['provider'] as String? ?? 'manual';
          var reference = (payment['reference_number'] as String?)?.trim();
          String? providerIntentId;
          if (provider == 'razorpay') {
            final profile = await profileRepository.getProfile(actor: widget.actor);
            final verified = await _onlinePaymentGateway.pay(
              amountPaise: payment['amount_paise'] as int,
              localOrderId: order.id,
              idempotencyKey: payment['key'] as String,
              businessName: profile['restaurant_name'] as String? ?? 'Restaurant',
              description: 'Bill ${order.orderNumber}',
            );
            if (verified.localOrderId != order.id ||
                verified.amountPaise != payment['amount_paise'] ||
                verified.localBillId != null) {
              throw StateError('Verified online payment does not match this local order and amount.');
            }
            reference = verified.paymentId;
            providerIntentId = verified.intentId;
          } else if (provider != 'manual') {
            throw StateError('Unsupported payment provider in saved checkout.');
          }
          await orderRepository.recordPayment(
            actor: widget.actor, orderId: order.id,
            idempotencyKey: payment['key'] as String,
            method: provider == 'razorpay' ? 'other' : payment['method'] as String,
            paymentProvider: provider,
            providerIntentId: providerIntentId,
            amountPaise: payment['amount_paise'] as int,
            referenceNumber: reference == null || reference.isEmpty ? null : reference,
          );
        }
      } else {
        // Resume checkout attempts saved by an older app version.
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
        cartLines.clear();
        submitting = false;
        selectedTableId = null;
        pendingCheckout = null;
      });
      await loadTables();
      final paidNow = (attempt['payments'] as List<dynamic>?)
        ?.fold<int>(0, (sum, raw) => sum + ((raw as Map)['amount_paise'] as int)) ?? order.totalPaise;
      final outstanding = order.totalPaise - paidNow;
      final confirmation = !canViewBillAmounts
          ? orderType == 'dine_in'
              ? 'Dine-in order ${order.orderNumber} sent to kitchen.'
              : 'Order ${order.orderNumber} placed.'
          : orderType == 'dine_in'
              ? 'Dine-in order ${order.orderNumber} sent to kitchen. Payment due after the meal: ${money(order.totalPaise)}'
              : outstanding > 0
                  ? 'Order ${order.orderNumber} placed. Outstanding balance: ${money(outstanding)}'
                  : 'Order ${order.orderNumber} placed and fully paid.';
      messenger.showSnackBar(SnackBar(content: Text(confirmation)));
    } catch (e) {
      if (!mounted) return;
      setState(() { error = e.toString(); submitting = false; });
    }
  }

  @override
  Widget build(BuildContext context) {
    final filtered = menuItems.where((item) =>
      (selectedCategoryId == null || item.categoryId == selectedCategoryId) &&
      item.name.toLowerCase().contains(search)).toList();
    return Material(color: Theme.of(context).scaffoldBackgroundColor, child: LayoutBuilder(builder: (context, constraints) {
      final tablet = constraints.maxWidth >= 960;
      final compact = constraints.maxWidth < 600;
      final narrow = constraints.maxWidth < 380;
      final searchField = TextField(
        controller: searchController,
        decoration: InputDecoration(
          prefixIcon: const Icon(Icons.search),
          hintText: 'Search menu items',
          suffixIcon: search.isEmpty ? null : IconButton(onPressed: searchController.clear, icon: const Icon(Icons.close)),
          border: const OutlineInputBorder(), isDense: true,
        ),
      );
      Widget categoriesRail() => Container(
        width: 148,
        decoration: BoxDecoration(color: Theme.of(context).colorScheme.surfaceContainerHighest.withValues(alpha: .45), borderRadius: BorderRadius.circular(12)),
        child: ListView(padding: const EdgeInsets.all(8), children: [
          _categoryTile('All items', null),
          for (final category in categories) _categoryTile(category.name, category.id),
        ]),
      );
      Widget categoriesStrip() => SizedBox(
        height: 44,
        child: ListView(scrollDirection: Axis.horizontal, children: [
          Padding(padding: const EdgeInsets.only(right: 6), child: ChoiceChip(label: const Text('All'), selected: selectedCategoryId == null, onSelected: (_) => setState(() => selectedCategoryId = null))),
          for (final category in categories)
            Padding(padding: const EdgeInsets.only(right: 6), child: ChoiceChip(label: Text(category.name), selected: selectedCategoryId == category.id, onSelected: (_) => setState(() => selectedCategoryId = category.id))),
        ]),
      );
      Widget menuGrid() => Expanded(
        child: loading ? const Center(child: CircularProgressIndicator())
          : error != null && menuItems.isEmpty ? Center(child: Text(error!))
          : filtered.isEmpty ? const Center(child: Text('No available menu items in this category.'))
          : GridView.builder(
              padding: const EdgeInsets.all(5),
              gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                crossAxisCount: compact ? 2 : constraints.maxWidth >= 700 ? 3 : 2,
                mainAxisSpacing: 8, crossAxisSpacing: 8,
                childAspectRatio: narrow ? 1.05 : compact ? 1.18 : 1.38,
              ),
              itemCount: filtered.length,
              itemBuilder: (context, index) {
                final item = filtered[index];
                final quantity = quantityFor(item);
                return Material(
                  color: Theme.of(context).colorScheme.surface,
                  borderRadius: BorderRadius.circular(12),
                  child: InkWell(
                    borderRadius: BorderRadius.circular(12),
                    onTap: submitting || pendingCheckout != null ? null : () => addCustomizedItem(item),
                    child: Container(
                      padding: const EdgeInsets.all(10),
                      decoration: BoxDecoration(border: Border.all(color: Theme.of(context).dividerColor.withValues(alpha: .65)), borderRadius: BorderRadius.circular(12)),
                      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                        Row(children: [
                          Icon(item.isVegetarian ? Icons.eco_outlined : Icons.restaurant, size: 16, color: item.isVegetarian ? Colors.green : Colors.deepOrange),
                          const Spacer(),
                          if (quantity > 0) CircleAvatar(radius: 12, child: Text('$quantity', style: const TextStyle(fontSize: 11))),
                        ]),
                        const Spacer(),
                        Text(item.name, maxLines: 2, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.w600)),
                        const SizedBox(height: 4),
                        Row(children: [
                          if (canViewBillAmounts) Expanded(child: Text(money(item.pricePaise), style: TextStyle(color: Theme.of(context).colorScheme.primary, fontWeight: FontWeight.bold))),
                          Icon(Icons.add_circle, color: Theme.of(context).colorScheme.primary),
                        ]),
                      ]),
                    ),
                  ),
                );
              },
            ),
      );
      final cartPanel = Card(
        margin: EdgeInsets.zero, clipBehavior: Clip.antiAlias,
        child: Padding(
          padding: const EdgeInsets.all(12),
          // Keep the order action and bill summary anchored while the item
          // list takes all remaining space and can scroll independently.
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Row(children: [
              Expanded(child: Text(pendingCheckout == null ? 'Current order' : 'Saved order • retry', style: Theme.of(context).textTheme.titleLarge?.copyWith(fontWeight: FontWeight.bold))),
              Text('$itemCount items', style: Theme.of(context).textTheme.bodySmall),
            ]),
            const SizedBox(height: 10),
            SegmentedButton<String>(
              segments: const [
                ButtonSegment(value: 'dine_in', label: Text('Dine In')),
                ButtonSegment(value: 'delivery', label: Text('Delivery')),
                ButtonSegment(value: 'takeaway', label: Text('Pickup')),
              ],
              selected: {orderType}, showSelectedIcon: false,
              onSelectionChanged: submitting || pendingCheckout != null ? null : (value) => setState(() { orderType = value.first; error = null; }),
            ),
            if (orderType == 'dine_in') ...[
              const SizedBox(height: 10),
              DropdownButtonFormField<String>(
                initialValue: availableTables.any((table) => table['id'] == selectedTableId) ? selectedTableId : null,
                decoration: InputDecoration(labelText: 'Select table', border: const OutlineInputBorder(), helperText: availableTables.isEmpty ? 'No available tables' : null),
                items: availableTables.map((table) => DropdownMenuItem<String>(value: table['id'] as String, child: Text('${table['name']} • ${table['capacity']} seats'))).toList(),
                onChanged: submitting || pendingCheckout != null || availableTables.isEmpty ? null : (value) => setState(() { selectedTableId = value; error = null; }),
              ),
            ],
            const Divider(height: 22),
            Expanded(child: _buildCartLines(scrollable: true)),
            const Divider(),
            if (canViewBillAmounts) ...[
              _totalRow('Subtotal', subtotalPaise),
              const SizedBox(height: 5),
              if (gstRateBasisPoints > 0 && gstSupplyType == 'intra_state') ...[
                _totalRow('CGST (${(gstRateBasisPoints / 200).toStringAsFixed(2)}%)', cgstPaise),
                _totalRow('SGST (${(gstRateBasisPoints / 200).toStringAsFixed(2)}%)', sgstPaise),
              ] else if (gstRateBasisPoints > 0)
                _totalRow('IGST (${(gstRateBasisPoints / 100).toStringAsFixed(2)}%)', igstPaise),
              const Divider(),
              _totalRow('Total', totalPaise, bold: true),
            ],
            if (error != null) Padding(padding: const EdgeInsets.only(top: 8), child: Text(error!, style: TextStyle(color: Theme.of(context).colorScheme.error))),
            const SizedBox(height: 10),
            SizedBox(
              width: double.infinity,
              child: FilledButton.icon(
                onPressed: itemCount == 0 || submitting ? null : checkout,
                icon: submitting ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2)) : Icon(orderType == 'dine_in' ? Icons.restaurant : Icons.payment),
                label: Text(submitting ? 'Processing…' : pendingCheckout != null ? 'Retry saved order' : orderType == 'dine_in' ? 'Place Order • Send KOT' : widget.actor.can(PosPermission.collectPayments) ? 'Place Order & Collect Payment' : 'Place Order'),
              ),
            ),
            if (orderType == 'dine_in') Padding(padding: const EdgeInsets.only(top: 4), child: Text('Payment can be collected after the meal.', textAlign: TextAlign.center, style: Theme.of(context).textTheme.bodySmall)),
          ]),
        ),
      );
      if (tablet) {
        return Padding(padding: const EdgeInsets.all(12), child: Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          categoriesRail(), const SizedBox(width: 12),
          Expanded(child: Column(children: [searchField, const SizedBox(height: 10), menuGrid()])),
          const SizedBox(width: 12), SizedBox(width: 360, child: cartPanel),
        ]));
      }
      final pagePadding = PosResponsive.pagePadding(context);
      Widget switchTile({required int index, required IconData icon, required String title, required String subtitle}) {
        final selected = mobilePane == index;
        return Expanded(child: Material(
          color: selected ? Theme.of(context).colorScheme.primaryContainer : Theme.of(context).colorScheme.surfaceContainerHighest.withValues(alpha: .55),
          borderRadius: BorderRadius.circular(12),
          child: InkWell(
            borderRadius: BorderRadius.circular(12),
            onTap: () => setState(() => mobilePane = index),
            child: Container(
              constraints: const BoxConstraints(minHeight: 62),
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: selected ? Theme.of(context).colorScheme.primary : Theme.of(context).dividerColor),
              ),
              child: Row(children: [
                Icon(icon, size: 22),
                const SizedBox(width: 8),
                Expanded(child: Column(mainAxisAlignment: MainAxisAlignment.center, crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text(title, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.w700)),
                  Text(subtitle, maxLines: 1, overflow: TextOverflow.ellipsis, style: Theme.of(context).textTheme.bodySmall),
                ])),
                if (selected) const Icon(Icons.check_circle, size: 18),
              ]),
            ),
          ),
        ));
      }

      return Padding(
        padding: EdgeInsets.all(pagePadding),
        child: Column(children: [
          Row(children: [
            switchTile(index: 0, icon: Icons.restaurant_menu, title: 'Billing order', subtitle: 'Menu & add items'),
            const SizedBox(width: 8),
            switchTile(index: 1, icon: Icons.receipt_long, title: 'Current order', subtitle: '$itemCount items • Payment'),
          ]),
          const SizedBox(height: 10),
          Expanded(child: mobilePane == 0
            ? Column(children: [
                searchField,
                const SizedBox(height: 8),
                categoriesStrip(),
                const SizedBox(height: 8),
                menuGrid(),
              ])
            : cartPanel),
        ]),
      );
    }));
  }

  Widget _categoryTile(String label, String? id) {
    final selected = selectedCategoryId == id;
    return Padding(
      padding: const EdgeInsets.only(bottom: 4),
      child: ListTile(
        dense: true, visualDensity: VisualDensity.compact, selected: selected,
        selectedTileColor: Theme.of(context).colorScheme.primaryContainer,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
        title: Text(label, maxLines: 2, overflow: TextOverflow.ellipsis, style: TextStyle(fontWeight: selected ? FontWeight.bold : FontWeight.normal)),
        onTap: () => setState(() => selectedCategoryId = id),
      ),
    );
  }

  Widget _buildCartLines({required bool scrollable}) {
    if (cartLines.isEmpty) {
      return const Padding(
        padding: EdgeInsets.symmetric(vertical: 18),
        child: Center(child: Text('Add items to start a bill.')),
      );
    }
    final rows = cartLines.map((line) {
      final unitPrice = line.item.pricePaise + line.modifierPricePaise;
      final details = [
        if (line.modifierNames.isNotEmpty) line.modifierNames.join(', '),
        if (line.instruction.isNotEmpty) line.instruction,
      ].join(' • ');
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 7),
        child: Row(children: [
          Expanded(child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(line.item.name, maxLines: 2, overflow: TextOverflow.ellipsis),
              if (canViewBillAmounts)
                Text('${line.quantity} × ${money(unitPrice)}',
                  style: Theme.of(context).textTheme.bodySmall),
              if (details.isNotEmpty) Text(details,
                style: Theme.of(context).textTheme.bodySmall),
              if (widget.actor.user.role == 'server')
                Align(
                  alignment: Alignment.centerLeft,
                  child: TextButton.icon(
                    onPressed: submitting || pendingCheckout != null
                        ? null : () => _editLineInstructions(line),
                    icon: Icon(line.instruction.isEmpty ? Icons.note_add_outlined : Icons.edit_note, size: 18),
                    label: Text(line.instruction.isEmpty ? 'Add instructions' : 'Edit instructions'),
                    style: TextButton.styleFrom(
                      padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 2),
                      visualDensity: VisualDensity.compact,
                      minimumSize: const Size(0, 32),
                      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    ),
                  ),
                ),
            ],
          )),
          IconButton(
            tooltip: 'Decrease quantity',
            visualDensity: VisualDensity.compact,
            constraints: const BoxConstraints.tightFor(width: 34, height: 34),
            padding: EdgeInsets.zero,
            onPressed: submitting || pendingCheckout != null
                ? null
                : () => setState(() {
                    line.quantity -= 1;
                    if (line.quantity <= 0) cartLines.remove(line);
                  }),
            icon: const Icon(Icons.remove_circle_outline, size: 19),
          ),
          Text('${line.quantity}', style: Theme.of(context).textTheme.bodyMedium),
          IconButton(
            tooltip: 'Increase quantity',
            visualDensity: VisualDensity.compact,
            constraints: const BoxConstraints.tightFor(width: 34, height: 34),
            padding: EdgeInsets.zero,
            onPressed: submitting || pendingCheckout != null
                ? null : () => setState(() => line.quantity += 1),
            icon: const Icon(Icons.add_circle_outline, size: 19),
          ),
          if (canViewBillAmounts) Text(money(unitPrice * line.quantity)),
          IconButton(
            tooltip: 'Remove line',
            onPressed: submitting || pendingCheckout != null
                ? null : () => setState(() => cartLines.remove(line)),
            icon: const Icon(Icons.delete_outline),
          ),
        ]),
      );
    }).toList();
    return scrollable ? ListView(children: rows) : Column(children: rows);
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


class _CheckoutOptionsDialog extends StatefulWidget {
  const _CheckoutOptionsDialog({
    required this.subtotalPaise,
    required this.taxPaise,
    required this.taxInclusive,
    required this.gstRateBasisPoints,
  });

  final int subtotalPaise;
  final int taxPaise;
  final bool taxInclusive;
  final int gstRateBasisPoints;

  @override
  State<_CheckoutOptionsDialog> createState() => _CheckoutOptionsDialogState();
}

class _CheckoutOptionsDialogState extends State<_CheckoutOptionsDialog> {
  final discount = TextEditingController(text: '0');
  final service = TextEditingController(text: '0');
  final cash = TextEditingController();
  final upi = TextEditingController();
  final card = TextEditingController();
  final razorpay = TextEditingController();
  final upiRef = TextEditingController();
  final cardRef = TextEditingController();
  String? validation;

  @override
  void dispose() {
    discount.dispose();
    service.dispose();
    cash.dispose();
    upi.dispose();
    card.dispose();
    razorpay.dispose();
    upiRef.dispose();
    cardRef.dispose();
    super.dispose();
  }


  int? _parseRupees(String value) {
    final text = value.trim();
    if (text.isEmpty) return 0;
    final parts = text.split('.');
    if (parts.length > 2 || parts.any((part) => part.isEmpty)) return null;
    final rupees = int.tryParse(parts[0]);
    if (rupees == null || rupees < 0 || rupees > 90000000000000) return null;
    if (parts.length == 1) return rupees * 100;
    if (parts[1].length > 2) return null;
    final fraction = int.tryParse(parts[1]);
    if (fraction == null) return null;
    return rupees * 100 + int.parse(parts[1].padRight(2, '0'));
  }

  static String _key() {
    final random = Random.secure();
    return List.generate(32, (_) => random.nextInt(16).toRadixString(16)).join();
  }

  static String _money(int paise) => '₹${(paise / 100).toStringAsFixed(2)}';

  @override
  Widget build(BuildContext context) {
    final discountValue = _parseRupees(discount.text);
    final serviceValue = _parseRupees(service.text);
    final int? due = discountValue == null || serviceValue == null
        ? null
        : calculateBillingCheckoutDuePaise(
            subtotalPaise: widget.subtotalPaise,
            taxPaise: widget.taxPaise,
            discountPaise: discountValue,
            serviceChargePaise: serviceValue,
            taxInclusive: widget.taxInclusive,
            gstRateBasisPoints: widget.gstRateBasisPoints,
          );

    return AlertDialog(
      title: const Text('Billing adjustments & payment'),
      content: SizedBox(
        width: PosResponsive.dialogWidth(context, maxWidth: 440),
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(
                controller: discount,
                keyboardType: const TextInputType.numberWithOptions(decimal: true),
                decoration: const InputDecoration(labelText: 'Discount (₹)'),
              ),
              TextField(
                controller: service,
                keyboardType: const TextInputType.numberWithOptions(decimal: true),
                decoration: const InputDecoration(labelText: 'Service charge (₹)'),
              ),
              const Divider(height: 24),
              if (due != null)
                Text('Amount due: ${_money(due)}',
                    style: Theme.of(context).textTheme.titleMedium),
              TextField(
                controller: cash,
                keyboardType: const TextInputType.numberWithOptions(decimal: true),
                decoration: const InputDecoration(labelText: 'Cash received (₹)'),
              ),
              TextField(
                controller: upi,
                keyboardType: const TextInputType.numberWithOptions(decimal: true),
                decoration: const InputDecoration(labelText: 'UPI received (₹)'),
              ),
              TextField(
                controller: upiRef,
                decoration: const InputDecoration(labelText: 'UPI reference (optional)'),
              ),
              TextField(
                controller: card,
                keyboardType: const TextInputType.numberWithOptions(decimal: true),
                decoration: const InputDecoration(labelText: 'Card received (₹)'),
              ),
              TextField(
                controller: razorpay,
                keyboardType: const TextInputType.numberWithOptions(decimal: true),
                decoration: const InputDecoration(
                  labelText: 'Razorpay online (Test Mode) received (₹)',
                  helperText: 'Requires a cloud-paired terminal and Razorpay Test Mode configuration.',
                ),
              ),
              TextField(
                controller: cardRef,
                decoration: const InputDecoration(labelText: 'Card reference (optional)'),
              ),
              if (validation != null)
                Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: Text(validation!,
                      style: TextStyle(color: Theme.of(context).colorScheme.error)),
                ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Cancel'),
        ),
        FilledButton(
          onPressed: () {
            final discountAmount = _parseRupees(discount.text);
            final serviceAmount = _parseRupees(service.text);
            final cashAmount = _parseRupees(cash.text);
            final upiAmount = _parseRupees(upi.text);
            final cardAmount = _parseRupees(card.text);
            final razorpayAmount = _parseRupees(razorpay.text);
            if (discountAmount == null || serviceAmount == null ||
                cashAmount == null || upiAmount == null || cardAmount == null || razorpayAmount == null) {
              setState(() => validation =
                  'Enter valid rupee amounts with up to two decimals.');
              return;
            }
            if (discountAmount > widget.subtotalPaise) {
              setState(() => validation = 'Discount cannot exceed subtotal.');
              return;
            }
            final dueAmount = calculateBillingCheckoutDuePaise(
              subtotalPaise: widget.subtotalPaise,
              taxPaise: widget.taxPaise,
              discountPaise: discountAmount,
              serviceChargePaise: serviceAmount,
              taxInclusive: widget.taxInclusive,
              gstRateBasisPoints: widget.gstRateBasisPoints,
            )!;
            if (razorpayAmount > 0 && razorpayAmount < 100) {
              setState(() => validation = 'Razorpay payments must be at least ₹1.00.');
              return;
            }
            final received = cashAmount + upiAmount + cardAmount + razorpayAmount;
            if (received <= 0) {
              setState(() => validation =
                  'Enter at least one payment amount; the remaining balance can stay outstanding.');
              return;
            }
            if (received > dueAmount) {
              setState(() => validation =
                  'Payments exceed the adjusted bill total.');
              return;
            }
            final legs = <Map<String, Object?>>[];
            if (cashAmount > 0) {
              legs.add({'key': _key(), 'method': 'cash', 'amount_paise': cashAmount});
            }
            if (upiAmount > 0) {
              legs.add({
                'key': _key(),
                'method': 'upi',
                'amount_paise': upiAmount,
                'reference_number': upiRef.text.trim(),
              });
            }
            if (cardAmount > 0) {
              legs.add({
                'key': _key(),
                'method': 'card',
                'amount_paise': cardAmount,
                'reference_number': cardRef.text.trim(),
              });
            }
            if (razorpayAmount > 0) {
              legs.add({
                'key': _key(),
                'method': 'other',
                'provider': 'razorpay',
                'amount_paise': razorpayAmount,
              });
            }
            Navigator.pop(context, {
              'discount_paise': discountAmount,
              'service_charge_paise': serviceAmount,
              'payments': legs,
            });
          },
          child: const Text('Continue'),
        ),
      ],
    );
  }
}