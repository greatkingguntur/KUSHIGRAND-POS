import 'dart:async';
import 'dart:typed_data';
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:sqflite/sqflite.dart' show ConflictAlgorithm;

import '../data/app_database.dart';
import '../data/auth_repository.dart';
import '../data/dining_table_repository.dart';
import '../data/menu_customization_repository.dart';
import '../data/menu_repository.dart';
import '../data/order_repository.dart';
import '../services/receipt_service.dart';
import 'package:printing/printing.dart';
import 'package:supabase_flutter/supabase_flutter.dart' as sb;

/// Customer-facing kiosk catalogue, cart and checkout. Staff navigation is
/// never exposed from the dedicated customer kiosk surface.
class KioskPage extends StatefulWidget {
  const KioskPage({super.key, required this.actor, this.dedicatedMode = false});
  final AuthSession actor;
  final bool dedicatedMode;

  @override
  State<KioskPage> createState() => _KioskPageState();
}

class _KioskCartLine {
  _KioskCartLine({
    required this.item,
    required this.optionIds,
    required this.optionNames,
    required this.modifierPaise,
    required this.notes,
  });

  final MenuItem item;
  final List<String> optionIds;
  final List<String> optionNames;
  final int modifierPaise;
  final String notes;
  int quantity = 1;

  int get totalPaise => (item.pricePaise + modifierPaise) * quantity;
  String get key => '${item.id}:${([...optionIds]..sort()).join(',')}:${notes.trim()}';
}

class _KioskPageState extends State<KioskPage> {
  final _menu = MenuRepository(AppDatabase.instance);
  final _customizations = MenuCustomizationRepository(AppDatabase.instance);
  final _tables = DiningTableRepository(AppDatabase.instance);
  final _orders = OrderRepository(AppDatabase.instance);
  final _customerName = TextEditingController();
  final _customerPhone = TextEditingController();
  final _search = TextEditingController();
  final Map<String, _KioskCartLine> _cart = {};

  List<MenuCategory> _categories = [];
  List<MenuItem> _items = [];
  List<Map<String, Object?>> _availableTables = [];
  String? _categoryId;
  String _orderType = 'takeaway';
  String? _tableId;
  String _outletLabel = 'Restaurant';
  String _outletId = 'default';
  String _tokenResetTime = '00:00';
  String _paymentChoice = 'pay_at_counter';
  bool _submitting = false;
  bool _enabled = true;
  bool _maintenanceMode = false;
  bool _loading = true;
  String? _error;
  Timer? _idleTimer;
  Timer? _heartbeatTimer;
  String? _terminalId;

  @override
  void initState() {
    super.initState();
    _load().then((_) {
      if (!mounted) return;
      _sendKioskHeartbeat();
      _heartbeatTimer?.cancel();
      _heartbeatTimer = Timer.periodic(const Duration(seconds: 45), (_) => _sendKioskHeartbeat());
    });
    _search.addListener(() { if (mounted) setState(() {}); });
    _resetIdleTimer();
  }

  @override
  void dispose() {
    _idleTimer?.cancel();
    _heartbeatTimer?.cancel();
    _search.dispose();
    _customerName.dispose();
    _customerPhone.dispose();
    super.dispose();
  }

  Future<Map<String, Object?>?> _loadCustomerOrderStatus(String orderId) async {
    final restaurantId = widget.actor.restaurantId;
    if (restaurantId != null && sb.Supabase.instance.client.auth.currentUser != null) {
      try {
        final response = await sb.Supabase.instance.client.rpc(
          'get_kiosk_customer_order_status',
          params: {'p_restaurant_id': restaurantId, 'p_order_id': orderId},
        );
        if (response is Map) return Map<String, Object?>.from(response);
      } catch (_) {
        // A just-submitted order may not have reached the cloud change feed yet.
      }
    }
    return _orders.getKioskOrderStatus(actor: widget.actor, orderId: orderId);
  }

  Future<void> _refreshOutletAvailability() async {
    final restaurantId = widget.actor.restaurantId;
    if (restaurantId == null ||
        sb.Supabase.instance.client.auth.currentUser == null) {
      throw StateError('Reconnect this kiosk to verify outlet availability.');
    }
    final response = await sb.Supabase.instance.client.rpc(
      'get_kiosk_outlet_availability',
      params: {'p_restaurant_id': restaurantId, 'p_outlet_id': _outletId},
    );
    if (response is! Map ||
        response['is_enabled'] is! bool ||
        response['maintenance_mode'] is! bool) {
      throw StateError('The server returned invalid kiosk availability settings.');
    }
    final enabled = response['is_enabled'] as bool;
    final maintenance = response['maintenance_mode'] as bool;
    final changed = enabled != _enabled || maintenance != _maintenanceMode;
    if (!changed) return;
    final db = await AppDatabase.instance.database;
    await db.update('kiosk_settings', {
      'is_enabled': enabled ? 1 : 0,
      'maintenance_mode': maintenance ? 1 : 0,
      'updated_at_utc_ms': DateTime.now().toUtc().millisecondsSinceEpoch,
    }, where: "id = 'default'");
    if (!mounted) return;
    setState(() {
      _enabled = enabled;
      _maintenanceMode = maintenance;
    });
    if (!enabled || maintenance) {
      await _clearCustomerSession(abandoned: true);
    }
  }

  Future<void> _sendKioskHeartbeat() async {
    try { await _refreshOutletAvailability(); } catch (_) {}
    final restaurantId = widget.actor.restaurantId;
    final terminalId = _terminalId;
    if (restaurantId == null || terminalId == null ||
        sb.Supabase.instance.client.auth.currentUser == null) {
      return;
    }
    try {
      await sb.Supabase.instance.client.rpc('upsert_kiosk_terminal', params: {
        'p_restaurant_id': restaurantId,
        'p_outlet_id': _outletId,
        'p_terminal_id': terminalId,
        'p_terminal_name': _outletLabel,
        'p_is_enabled': _enabled,
        'p_maintenance_mode': _maintenanceMode,
      });
    } catch (_) {
      // Keep the customer flow usable during a temporary heartbeat outage.
    }
  }

  Future<void> _recordOperationalEvent(
    String eventType, {
    Map<String, Object?> details = const {},
  }) async {
    try {
      await _orders.recordKioskOperationalEvent(
        actor: widget.actor, eventType: eventType, details: details,
      );
    } catch (_) {}
    final restaurantId = widget.actor.restaurantId;
    final terminalId = _terminalId;
    if (restaurantId == null || terminalId == null ||
        sb.Supabase.instance.client.auth.currentUser == null) {
      return;
    }
    final eventKey = '$eventType-${DateTime.now().microsecondsSinceEpoch}';
    try {
      await sb.Supabase.instance.client.rpc('record_kiosk_operational_event', params: {
        'p_restaurant_id': restaurantId,
        'p_outlet_id': _outletId,
        'p_terminal_id': terminalId,
        'p_event_type': eventType,
        'p_idempotency_key': eventKey,
        'p_details': details,
        'p_order_id': details['order_id'],
      });
    } catch (_) {}
  }

  Future<void> _clearCustomerSession({bool abandoned = false}) async {
    final hasCustomerData = _cart.isNotEmpty ||
        _customerName.text.trim().isNotEmpty ||
        _customerPhone.text.trim().isNotEmpty ||
        _tableId != null;
    if (hasCustomerData) {
      try {
        await _recordOperationalEvent(
          abandoned ? 'session_abandoned' : 'session_cleared',
          details: {'cart_line_count': _cart.length, 'order_type': _orderType},
        );
      } catch (_) {
        // Session clearing is a privacy action and must not depend on audit availability.
      }
    }
    if (!mounted) return;
    setState(() {
      _cart.clear();
      _search.clear();
      _customerName.clear();
      _customerPhone.clear();
      _categoryId = null;
      _orderType = 'takeaway';
      _tableId = null;
      _paymentChoice = 'pay_at_counter';
    });
    _resetIdleTimer();
  }

  void _resetIdleTimer() {
    _idleTimer?.cancel();
    _idleTimer = Timer(const Duration(minutes: 3), () {
      if (!mounted) return;
      _clearCustomerSession(abandoned: _cart.isNotEmpty ||
          _customerName.text.trim().isNotEmpty ||
          _customerPhone.text.trim().isNotEmpty);
    });
  }

  Future<void> _load() async {
    setState(() { _loading = true; _error = null; });
    try {
      final db = await AppDatabase.instance.database;
      final settings = await db.query('kiosk_settings', where: "id = 'default'", limit: 1);
      if (settings.isNotEmpty) {
        _enabled = settings.single['is_enabled'] == 1;
        _maintenanceMode = settings.single['maintenance_mode'] == 1;
        _terminalId = settings.single['terminal_id'] as String?;
        _outletLabel = (settings.single['outlet_label'] as String?)?.trim().isNotEmpty == true
            ? settings.single['outlet_label'] as String
            : (widget.actor.restaurantName ?? 'Restaurant');
        _outletId = (settings.single['outlet_id'] as String?)?.trim().isNotEmpty == true
            ? settings.single['outlet_id'] as String
            : 'default';
        final resetHour = settings.single['token_reset_hour'] as int? ?? 0;
        final resetMinute = settings.single['token_reset_minute'] as int? ?? 0;
        _tokenResetTime = '${resetHour.toString().padLeft(2, '0')}:${resetMinute.toString().padLeft(2, '0')}';
      } else {
        _outletLabel = widget.actor.restaurantName ?? 'Restaurant';
      }
      if (_terminalId == null || _terminalId!.trim().isEmpty) {
        _terminalId = 'kiosk-${widget.actor.user.id}-${DateTime.now().microsecondsSinceEpoch}';
        await db.insert('kiosk_settings', {
          'id': 'default',
          'restaurant_id': widget.actor.restaurantId,
          'outlet_label': _outletLabel,
          'outlet_id': _outletId,
          'terminal_id': _terminalId,
          'is_enabled': _enabled ? 1 : 0,
          'maintenance_mode': _maintenanceMode ? 1 : 0,
          'updated_at_utc_ms': DateTime.now().toUtc().millisecondsSinceEpoch,
        }, conflictAlgorithm: ConflictAlgorithm.replace);
      } else {
        await db.update('kiosk_settings', {'terminal_id': _terminalId},
          where: "id = 'default' AND terminal_id IS NULL");
      }
      final categories = await _menu.getCategories(actor: widget.actor, activeOnly: true);
      final items = await _menu.getMenuItems(
        actor: widget.actor,
        categoryId: _categoryId,
        availableOnly: true,
      );
      List<Map<String, Object?>> tables = [];
      if (widget.actor.can(PosPermission.viewTables)) {
        try {
          tables = (await _tables.getTables(actor: widget.actor))
              .where((row) => row['active_order_id'] == null)
              .toList();
        } catch (_) {
          tables = [];
        }
      }
      if (!mounted) return;
      setState(() {
        _categories = categories;
        _items = items;
        _availableTables = tables;
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() { _error = e.toString(); _loading = false; });
    }
  }

  String _money(int paise) =>
      '₹${(paise ~/ 100)}.${(paise % 100).toString().padLeft(2, '0')}';

  List<MenuItem> get _visibleItems {
    final query = _search.text.trim().toLowerCase();
    return _items.where((item) {
      final matchesCategory = _categoryId == null || item.categoryId == _categoryId;
      final matchesSearch = query.isEmpty ||
          item.name.toLowerCase().contains(query) ||
          (item.description ?? '').toLowerCase().contains(query);
      return matchesCategory && matchesSearch && item.isAvailable;
    }).toList();
  }

  Future<void> _addItem(MenuItem item) async {
    _resetIdleTimer();
    final groups = await _customizations.getGroups(
      actor: widget.actor, menuItemId: item.id, activeOnly: true,
    );
    final options = <String, List<MenuModifierOption>>{};
    for (final group in groups) {
      options[group.id] = await _customizations.getOptions(
        actor: widget.actor, groupId: group.id, availableOnly: true,
      );
    }

    if (!mounted) return;
    final result = await showDialog<Map<String, Object?>>(
      context: context,
      builder: (_) => _KioskCustomizeDialog(item: item, groups: groups, options: options),
    );
    if (result == null || !mounted) return;
    final line = _KioskCartLine(
      item: item,
      optionIds: List<String>.from(result['ids']! as List),
      optionNames: List<String>.from(result['names']! as List),
      modifierPaise: result['price']! as int,
      notes: result['notes']! as String,
    );
    setState(() {
      final existing = _cart[line.key];
      if (existing == null) {
        _cart[line.key] = line;
      } else {
        existing.quantity++;
      }
    });
  }

  Future<void> _configure() async {
    if (!widget.actor.isOwner) return;
    final label = TextEditingController(text: _outletLabel);
    final outlet = TextEditingController(text: _outletId);
    final resetTime = TextEditingController(text: _tokenResetTime);
    bool enabled = _enabled;
    bool maintenance = _maintenanceMode;
    final saved = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, refresh) => AlertDialog(
          title: const Text('Kiosk settings'),
          content: SizedBox(width: 380, child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('Enable customer kiosk'),
                value: enabled,
                onChanged: (value) => refresh(() => enabled = value),
              ),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('Maintenance mode'),
                subtitle: const Text('Temporarily stop new customer orders.'),
                value: maintenance,
                onChanged: (value) => refresh(() => maintenance = value),
              ),
              TextField(
                controller: outlet,
                decoration: const InputDecoration(
                  labelText: 'Outlet ID for token sequence',
                  helperText: 'Use a stable unique ID per outlet.',
                ),
              ),
              TextField(
                controller: resetTime,
                keyboardType: TextInputType.datetime,
                decoration: const InputDecoration(
                  labelText: 'Daily token reset time (HH:mm)',
                  helperText: 'Shared by all kiosks assigned to this outlet.',
                ),
              ),
              TextField(
                controller: label,
                decoration: const InputDecoration(
                  labelText: 'Outlet / kiosk display name',
                  helperText: 'This kiosk remains assigned to the signed-in restaurant.',
                ),
              ),
            ],
          )),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
            FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Save')),
          ],
        ),
      ),
    );
    if (!mounted) {
      label.dispose(); outlet.dispose(); resetTime.dispose();
      return;
    }
    if (saved == true) {
      final resetParts = resetTime.text.trim().split(':');
      final resetHour = resetParts.length == 2 ? int.tryParse(resetParts[0]) : null;
      final resetMinute = resetParts.length == 2 ? int.tryParse(resetParts[1]) : null;
      if (resetHour == null || resetMinute == null || resetHour < 0 || resetHour > 23 || resetMinute < 0 || resetMinute > 59) {
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Enter a valid reset time in HH:mm format.')));
        label.dispose(); outlet.dispose(); resetTime.dispose();
        return;
      }
      final restaurantId = widget.actor.restaurantId;
      if (restaurantId == null || sb.Supabase.instance.client.auth.currentUser == null) {
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Reconnect this kiosk to save outlet token settings.')));
        label.dispose(); outlet.dispose(); resetTime.dispose();
        return;
      }
      final cleanOutletId = outlet.text.trim().isEmpty ? 'default' : outlet.text.trim();
      try {
        await sb.Supabase.instance.client.rpc('configure_kiosk_outlet_settings', params: {
          'p_restaurant_id': restaurantId,
          'p_outlet_id': cleanOutletId,
          'p_token_reset_time': resetTime.text.trim(),
        });
        await sb.Supabase.instance.client.rpc('set_kiosk_outlet_availability', params: {
          'p_restaurant_id': restaurantId,
          'p_outlet_id': cleanOutletId,
          'p_is_enabled': enabled,
          'p_maintenance_mode': maintenance,
        });
      } catch (error) {
        if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Could not save cloud outlet settings: $error')));
        label.dispose(); outlet.dispose(); resetTime.dispose();
        return;
      }
      final cleanLabel = label.text.trim();
      final db = await AppDatabase.instance.database;
      await db.insert('kiosk_settings', {
        'id': 'default',
        'restaurant_id': widget.actor.restaurantId,
        'outlet_label': cleanLabel.isEmpty ? 'Restaurant' : cleanLabel,
        'outlet_id': cleanOutletId,
        'token_reset_hour': resetHour,
        'token_reset_minute': resetMinute,
        'is_enabled': enabled ? 1 : 0,
        'maintenance_mode': maintenance ? 1 : 0,
        'terminal_id': _terminalId,
        'updated_at_utc_ms': DateTime.now().toUtc().millisecondsSinceEpoch,
      }, conflictAlgorithm: ConflictAlgorithm.replace);
      if (!mounted) return;
      if (_maintenanceMode != maintenance) {
        await _recordOperationalEvent(
          maintenance ? 'maintenance_enabled' : 'maintenance_disabled',
          details: {'outlet_id': cleanOutletId},
        );
      }
      if (_enabled != enabled) {
        await _recordOperationalEvent(
          enabled ? 'kiosk_enabled' : 'kiosk_disabled',
          details: {'outlet_id': cleanOutletId},
        );
      }
      setState(() {
        _enabled = enabled;
        _maintenanceMode = maintenance;
        _outletLabel = cleanLabel.isEmpty ? 'Restaurant' : cleanLabel;
        _outletId = cleanOutletId;
        _tokenResetTime = '${resetHour.toString().padLeft(2, '0')}:${resetMinute.toString().padLeft(2, '0')}';
        if (!enabled || maintenance) _cart.clear();
      });
      await _sendKioskHeartbeat();
    }
    label.dispose();
    outlet.dispose();
    resetTime.dispose();
  }

  Future<void> _showOperationsDashboard() async {
    try {
      final summary = await _orders.getKioskOperationsSummary(actor: widget.actor);
      List<Map<String, dynamic>> terminals = [];
      final restaurantId = widget.actor.restaurantId;
      if (restaurantId != null && sb.Supabase.instance.client.auth.currentUser != null) {
        try {
          final response = await sb.Supabase.instance.client.rpc(
            'get_kiosk_terminal_status', params: {'p_restaurant_id': restaurantId},
          );
          if (response is List) {
            terminals = response.whereType<Map>().map((row) => Map<String, dynamic>.from(row)).toList();
          }
        } catch (_) {}
      }
      if (!mounted) return;
      showDialog<void>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('Kiosk operations'),
          content: SizedBox(
            width: 420,
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: Icon(
                  summary['kiosk_status'] == 'active' ? Icons.check_circle : Icons.pause_circle,
                  color: summary['kiosk_status'] == 'active'
                      ? Theme.of(ctx).colorScheme.primary : Theme.of(ctx).colorScheme.error,
                ),
                title: Text('This kiosk: ${summary['kiosk_status']}'),
                subtitle: Text('Active kiosk terminals on this device: ${summary['active_kiosks']}'),
              ),
              const Divider(),
              _KioskMetricRow(label: "Today's kiosk orders", value: '${summary['order_count']}'),
              _KioskMetricRow(label: "Today's order sales", value: _money(summary['order_sales_paise'] as int)),
              _KioskMetricRow(label: "Today's collected", value: _money(summary['collected_paise'] as int)),
              _KioskMetricRow(label: 'Active orders', value: '${summary['active_orders']}'),
              _KioskMetricRow(label: 'Failed checkouts', value: '${summary['failed_checkouts']}'),
              _KioskMetricRow(label: 'Abandoned sessions', value: '${summary['abandoned_sessions']}'),
              if (terminals.isNotEmpty) ...[
                const Divider(),
                Align(alignment: Alignment.centerLeft,
                  child: Text('Registered kiosks', style: Theme.of(ctx).textTheme.titleSmall)),
                for (final terminal in terminals)
                  ListTile(
                    dense: true,
                    contentPadding: EdgeInsets.zero,
                    leading: const Icon(Icons.tablet_android),
                    title: Text(terminal['terminal_name']?.toString() ?? 'Self-Service Kiosk'),
                    subtitle: Text(
                      'Outlet ${terminal['outlet_id']} · Orders ${terminal['orders_total'] ?? 0} · '
                      'Sales ${_money((terminal['sales_total_paise'] as num?)?.toInt() ?? 0)} · '
                      'Failed ${terminal['failed_checkouts_total'] ?? 0} · '
                      'Abandoned ${terminal['abandoned_sessions_total'] ?? 0}',
                    ),
                    trailing: Text((terminal['terminal_status'] ?? 'unknown').toString().toUpperCase()),
                  ),
              ],
              const SizedBox(height: 8),
              const Text('Metrics are local to this kiosk device. Cross-device live monitoring requires each terminal to be online and reporting.',
                style: TextStyle(fontSize: 12)),
            ]),
          ),
          actions: [TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Close'))],
        ),
      );
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Could not load kiosk operations: $error')),
        );
      }
    }
  }

  int get _cartTotal => _cart.values.fold<int>(0, (sum, line) => sum + line.totalPaise);
  int get _cartCount => _cart.values.fold<int>(0, (sum, line) => sum + line.quantity);

  Future<void> _selectTable() async {
    if (_availableTables.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('No available dining tables are configured.')),
      );
      return;
    }
    final selected = await showModalBottomSheet<String>(
      context: context,
      showDragHandle: true,
      builder: (ctx) => SafeArea(child: ListView(
        shrinkWrap: true,
        children: [
          const ListTile(title: Text('Choose your table')),
          for (final table in _availableTables)
            ListTile(
              leading: const Icon(Icons.table_restaurant_outlined),
              title: Text(table['name'] as String),
              subtitle: Text('Seats ${table['capacity']}'),
              onTap: () => Navigator.pop(ctx, table['id'] as String),
            ),
        ],
      )),
    );
    if (selected != null && mounted) setState(() => _tableId = selected);
  }

  Future<void> _submitOrder() async {
    if (_submitting || _cart.isEmpty) return;
    if (_orderType == 'dine_in' && _tableId == null) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Select and confirm your table before placing the order.')));
      return;
    }
    setState(() => _submitting = true);
    try {
      await _refreshOutletAvailability();
      if (!_enabled || _maintenanceMode) {
        throw StateError(_maintenanceMode ? 'This kiosk is under maintenance.' : 'Kiosk ordering is disabled by the restaurant.');
      }
      final restaurantId = widget.actor.restaurantId;
      if (restaurantId == null || sb.Supabase.instance.client.auth.currentUser == null) {
        throw StateError('Reconnect this kiosk to its restaurant account to validate prices and issue a globally unique token.');
      }
      final priorAttempt = await _orders.getKioskCheckoutAttempt();
      final key = (priorAttempt?['idempotency_key'] as String?) ??
          'kiosk-${widget.actor.user.id}-${DateTime.now().microsecondsSinceEpoch}';
      await _orders.saveKioskCheckoutAttempt({'idempotency_key': key});
      final serverSubtotal = await sb.Supabase.instance.client.rpc(
        'validate_kiosk_order_prices',
        params: {
          'p_restaurant_id': restaurantId,
          'p_items': _cart.values.map((line) => {
            'menu_item_id': line.item.id,
            'quantity_milli': line.quantity * 1000,
            'option_ids': line.optionIds,
          }).toList(),
        },
      );
      if (serverSubtotal is! num || serverSubtotal.toInt() != _cartTotal) {
        await _orders.completeKioskCheckoutAttempt();
        throw StateError('The menu price or availability changed. Please refresh the menu and review your cart.');
      }
      final created = await _orders.createOrder(
        actor: widget.actor, idempotencyKey: key, orderType: _orderType,
        kioskOrder: true,
        tableId: _orderType == 'dine_in' ? _tableId : null,
        customerName: _customerName.text.trim().isEmpty ? null : _customerName.text.trim(),
        customerPhone: _customerPhone.text.trim().isEmpty ? null : _customerPhone.text.trim(),
        lines: _cart.values.map((line) => OrderLineInput(
          menuItemId: line.item.id, quantityMilli: line.quantity * 1000,
          notes: line.notes, selectedModifierOptionIds: line.optionIds,
        )).toList(),
      );
      final allocated = await sb.Supabase.instance.client.rpc(
        'allocate_kiosk_order_token',
        params: {
          'p_restaurant_id': restaurantId,
          'p_outlet_id': _outletId,
          'p_order_id': created.id,
        },
      );
      if (allocated is! Map || allocated['token'] is! num || allocated['business_day'] is! String) {
        throw StateError('The server did not return a valid customer token.');
      }
      final businessDay = allocated['business_day'] as String;
      final token = await _orders.assignKioskToken(
        actor: widget.actor, orderId: created.id, outletId: _outletId,
        paymentPreference: _paymentChoice,
        authoritativeToken: (allocated['token'] as num).toInt(), businessDayOverride: businessDay,
      );
      final status = await _loadCustomerOrderStatus(created.id);
      final submittedOrderType = _orderType;
      final submittedTableRows = _availableTables.where((t) => t['id'] == _tableId).toList();
      final submittedTableName = _orderType == 'dine_in' && submittedTableRows.isNotEmpty
          ? submittedTableRows.first['name'] as String
          : null;
      final submittedPaymentChoice = _paymentChoice;
      await _orders.completeKioskCheckoutAttempt();
      await _recordOperationalEvent(
        'checkout_completed',
        details: {'order_id': created.id, 'order_number': created.orderNumber, 'token': token, 'total_paise': created.totalPaise},
      );
      if (!mounted) return;
      setState(() { _cart.clear(); _customerName.clear(); _customerPhone.clear(); _tableId = null; _orderType = 'takeaway'; _paymentChoice = 'pay_at_counter'; });
      await showDialog<void>(
        context: context, barrierDismissible: false,
        builder: (dialogContext) {
          var currentStatus = status?['status'] as String? ?? 'received';
          var currentPayment = status?['payment_status'] as String? ?? 'unpaid';
          Timer? statusRefreshTimer;
          Timer? statusDismissTimer;
          return StatefulBuilder(builder: (dialogContext, refreshStatus) {
            statusDismissTimer ??= Timer(const Duration(minutes: 3), () {
              if (dialogContext.mounted) {
                statusRefreshTimer?.cancel();
                Navigator.of(dialogContext).pop();
              }
            });
            statusRefreshTimer ??= Timer.periodic(const Duration(seconds: 5), (_) async {
              if (!dialogContext.mounted) {
                statusRefreshTimer?.cancel();
                return;
              }
              try {
                final latest = await _loadCustomerOrderStatus(created.id);
                if (!dialogContext.mounted || latest == null) return;
                refreshStatus(() {
                  currentStatus = latest['status'] as String? ?? currentStatus;
                  currentPayment = latest['payment_status'] as String? ?? currentPayment;
                });
              } catch (_) {}
            });
            return AlertDialog(
          title: const Text('Order received'),
          content: Column(mainAxisSize: MainAxisSize.min, children: [
            const Icon(Icons.check_circle_outline, size: 52, color: Colors.green),
            const SizedBox(height: 8),
            const Text('Your order has been sent to the kitchen.'),
            const SizedBox(height: 12),
            Text('TOKEN  $token', style: Theme.of(dialogContext).textTheme.headlineMedium),
            Text('Order ${created.orderNumber}'),
            if (submittedOrderType == 'dine_in' && submittedTableName != null) Text('Table: $submittedTableName'),
            Text('Amount ${_money(created.totalPaise)}'),
            const SizedBox(height: 8),
            Text('Order status: ${currentStatus.toUpperCase()}',
              style: Theme.of(dialogContext).textTheme.titleMedium?.copyWith(fontWeight: FontWeight.bold)),
            Text('Payment: ${currentPayment.toUpperCase()} · ${submittedPaymentChoice == 'cash_at_counter' ? 'Cash at counter' : 'Pay at counter'}'),
            TextButton.icon(
              onPressed: () async {
                final latest = await _loadCustomerOrderStatus(created.id);
                refreshStatus(() {
                  currentStatus = latest?['status'] as String? ?? currentStatus;
                  currentPayment = latest?['payment_status'] as String? ?? currentPayment;
                });
              },
              icon: const Icon(Icons.refresh), label: const Text('Refresh order status'),
            ),
          ]),
          actions: [
            TextButton(onPressed: () async {
              try {
                final orderRows = await _orders.getOrders(actor: widget.actor);
                final order = orderRows.firstWhere((row) => row['id'] == created.id);
                final items = await _orders.getOrderItems(created.id, actor: widget.actor);
                final payments = await _orders.getOrderPayments(created.id, actor: widget.actor);
                final bytes = await ReceiptService().buildReceiptPdf(order: {...order, 'kiosk_token': token}, items: items, payments: payments);
                await Printing.layoutPdf(onLayout: (_) async => Uint8List.fromList(bytes));
              } catch (error) {
                if (dialogContext.mounted) ScaffoldMessenger.of(dialogContext).showSnackBar(SnackBar(content: Text('Receipt printing is unavailable: $error')));
              }
            }, child: const Text('Print receipt')),
            FilledButton(onPressed: () { statusRefreshTimer?.cancel(); statusDismissTimer?.cancel(); Navigator.pop(dialogContext); }, child: const Text('Done')),
          ],
        );
          });
        },
      );
    } catch (error) {
      try {
        await _recordOperationalEvent(
          'checkout_failed',
          details: {'message': error.toString().substring(0, error.toString().length.clamp(0, 500))},
        );
      } catch (_) {}
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Could not place order: $error')));
    } finally {
      if (mounted) setState(() => _submitting = false);
    }
  }
  void _showCart() {
    _resetIdleTimer();
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, refresh) => SafeArea(
          child: Padding(
            padding: EdgeInsets.fromLTRB(20, 8, 20, MediaQuery.viewInsetsOf(ctx).bottom + 20),
            child: SizedBox(
              height: MediaQuery.sizeOf(ctx).height * .72,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text('Your order', style: Theme.of(ctx).textTheme.headlineSmall),
                  const SizedBox(height: 12),
                  Expanded(child: _cart.isEmpty
                    ? const Center(child: Text('Your cart is empty.'))
                    : ListView(children: _cart.values.map((line) => ListTile(
                        contentPadding: EdgeInsets.zero,
                        title: Text(line.item.name),
                        subtitle: Text([
                          if (line.optionNames.isNotEmpty) line.optionNames.join(', '),
                          if (line.notes.isNotEmpty) line.notes,
                        ].join(' · ')),
                        trailing: Row(mainAxisSize: MainAxisSize.min, children: [
                          IconButton(
                            onPressed: () => refresh(() {
                              if (line.quantity > 1) {
                                line.quantity--;
                              } else {
                                _cart.remove(line.key);
                              }
                              setState(() {});
                            }),
                            icon: const Icon(Icons.remove_circle_outline),
                          ),
                          Text('${line.quantity}'),
                          IconButton(
                            onPressed: () => refresh(() { line.quantity++; setState(() {}); }),
                            icon: const Icon(Icons.add_circle_outline),
                          ),
                          Text(_money(line.totalPaise)),
                        ]),
                      )).toList())),
                  const Divider(),
                  TextField(controller: _customerName, decoration: const InputDecoration(labelText: 'Customer name (optional)')),
                  const SizedBox(height: 8),
                  TextField(controller: _customerPhone, keyboardType: TextInputType.phone, decoration: const InputDecoration(labelText: 'Mobile number (optional)')),
                  const SizedBox(height: 8),
                  SegmentedButton<String>(
                    segments: const [
                      ButtonSegment(value: 'dine_in', label: Text('Dine-in'), icon: Icon(Icons.table_restaurant)),
                      ButtonSegment(value: 'takeaway', label: Text('Takeaway'), icon: Icon(Icons.shopping_bag_outlined)),
                    ],
                    selected: {_orderType},
                    onSelectionChanged: (value) => refresh(() {
                      _orderType = value.first;
                      if (_orderType != 'dine_in') _tableId = null;
                    }),
                  ),
                  if (_orderType == 'dine_in') ...[
                    const SizedBox(height: 8),
                    OutlinedButton.icon(
                      onPressed: () async { await _selectTable(); refresh(() {}); },
                      icon: const Icon(Icons.table_restaurant),
                      label: Text(_tableId == null
                        ? 'Select table'
                        : 'Table ${_availableTables.firstWhere((t) => t['id'] == _tableId, orElse: () => {'name': 'Selected table'})['name']}'),
                    ),
                  ],
                  const SizedBox(height: 12),
                  Row(children: [const Expanded(child: Text('Estimated subtotal')), Text(_money(_cartTotal), style: Theme.of(ctx).textTheme.titleLarge)]),
                  const SizedBox(height: 8),
                  SegmentedButton<String>(
                    segments: const [ButtonSegment(value: 'pay_at_counter', label: Text('Pay at counter')), ButtonSegment(value: 'cash_at_counter', label: Text('Cash at counter'))],
                    selected: {_paymentChoice}, onSelectionChanged: (values) => refresh(() => _paymentChoice = values.first),
                  ),
                  const Padding(padding: EdgeInsets.only(top: 6), child: Text('Payment is not collected here. Your order remains UNPAID until the counter confirms receipt. Online payment is not enabled for this kiosk yet.')),
                  const SizedBox(height: 12),
                  FilledButton.icon(
                    onPressed: _submitting ? null : () async { await _submitOrder(); if (ctx.mounted && !_submitting && _cart.isEmpty) Navigator.pop(ctx); },
                    icon: _submitting ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2)) : const Icon(Icons.check_circle_outline),
                    label: Text(_submitting ? 'Placing order…' : 'Confirm order'),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final wide = MediaQuery.sizeOf(context).width >= 900;
    return GestureDetector(
      behavior: HitTestBehavior.translucent,
      onTap: _resetIdleTimer,
      onPanDown: (_) => _resetIdleTimer(),
      child: Scaffold(
        appBar: AppBar(
          automaticallyImplyLeading: false,
          title: Row(children: [
            SvgPicture.asset('assets/funtastik_brand_logo.svg', width: 34, height: 34,
              placeholderBuilder: (_) => const Icon(Icons.restaurant, size: 30)),
            const SizedBox(width: 10),
            Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(_outletLabel, maxLines: 1, overflow: TextOverflow.ellipsis),
              Text('Self-Service Ordering', style: Theme.of(context).textTheme.labelSmall),
            ])),
          ]),
          actions: [
            if (widget.actor.isOwner && !widget.dedicatedMode) ...[
              IconButton(tooltip: 'Kiosk operations dashboard', onPressed: _showOperationsDashboard, icon: const Icon(Icons.monitor_heart_outlined)),
              IconButton(tooltip: 'Kiosk settings', onPressed: _configure, icon: const Icon(Icons.settings_outlined)),
            ],
            IconButton(
              tooltip: 'View cart',
              onPressed: _showCart,
              icon: Badge(label: Text('$_cartCount'), child: const Icon(Icons.shopping_cart_outlined)),
            ),
            const SizedBox(width: 8),
          ],
        ),
        body: (!_enabled || _maintenanceMode)
          ? Center(child: Column(mainAxisSize: MainAxisSize.min, children: [
              const Icon(Icons.pause_circle_outline, size: 56),
              const SizedBox(height: 12),
              Text(_maintenanceMode ? 'Kiosk is under maintenance' : 'Kiosk is currently unavailable', style: Theme.of(context).textTheme.titleLarge),
              if (widget.actor.isOwner && !widget.dedicatedMode) TextButton(onPressed: _configure, child: const Text('Configure kiosk')),
            ]))
          : _loading
            ? const Center(child: CircularProgressIndicator())
            : _error != null
              ? Center(child: Padding(
                  padding: const EdgeInsets.all(24),
                  child: Column(mainAxisSize: MainAxisSize.min, children: [
                    Text(_error!, textAlign: TextAlign.center),
                    const SizedBox(height: 12),
                    FilledButton(onPressed: _load, child: const Text('Retry')),
                  ]),
                ))
              : Column(children: [
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
                    child: TextField(
                      controller: _search,
                      decoration: InputDecoration(
                        prefixIcon: const Icon(Icons.search),
                        hintText: 'Search food and drinks',
                        border: OutlineInputBorder(borderRadius: BorderRadius.circular(16)),
                      ),
                    ),
                  ),
                  SizedBox(
                    height: 54,
                    child: ListView(
                      scrollDirection: Axis.horizontal,
                      padding: const EdgeInsets.symmetric(horizontal: 12),
                      children: [
                        Padding(padding: const EdgeInsets.symmetric(horizontal: 4),
                          child: ChoiceChip(
                            label: const Text('All items'),
                            selected: _categoryId == null,
                            onSelected: (_) => setState(() => _categoryId = null),
                          )),
                        for (final category in _categories)
                          Padding(padding: const EdgeInsets.symmetric(horizontal: 4),
                            child: ChoiceChip(
                              label: Text(category.name),
                              selected: _categoryId == category.id,
                              onSelected: (_) => setState(() => _categoryId = category.id),
                            )),
                      ],
                    ),
                  ),
                  Expanded(child: _visibleItems.isEmpty
                    ? const Center(child: Text('No available menu items found.'))
                    : GridView.builder(
                        padding: const EdgeInsets.all(16),
                        gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                          crossAxisCount: wide ? 4 : 2,
                          crossAxisSpacing: 14,
                          mainAxisSpacing: 14,
                          childAspectRatio: wide ? 1.12 : .82,
                        ),
                        itemCount: _visibleItems.length,
                        itemBuilder: (ctx, index) {
                          final item = _visibleItems[index];
                          return Card(
                            clipBehavior: Clip.antiAlias,
                            child: InkWell(
                              onTap: () => _addItem(item),
                              child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                                Expanded(child: item.imageUrl != null && item.imageUrl!.isNotEmpty
                                  ? Image.network(item.imageUrl!, fit: BoxFit.cover,
                                      errorBuilder: (_, __, ___) => _photoPlaceholder())
                                  : _photoPlaceholder()),
                                Padding(
                                  padding: const EdgeInsets.fromLTRB(12, 8, 12, 12),
                                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                                    Row(children: [
                                      Icon(Icons.circle, size: 10,
                                        color: item.isVegetarian ? Colors.green : Colors.red),
                                      const SizedBox(width: 6),
                                      Expanded(child: Text(item.name, maxLines: 1, overflow: TextOverflow.ellipsis,
                                        style: Theme.of(context).textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w700))),
                                    ]),
                                    if ((item.description ?? '').isNotEmpty)
                                      Text(item.description!, maxLines: 2, overflow: TextOverflow.ellipsis,
                                        style: Theme.of(context).textTheme.bodySmall),
                                    const SizedBox(height: 5),
                                    Text(_money(item.pricePaise), style: Theme.of(context).textTheme.titleMedium),
                                  ]),
                                ),
                              ]),
                            ),
                          );
                        },
                      )),
                  if (_cart.isNotEmpty)
                    SafeArea(top: false, child: Padding(
                      padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
                      child: FilledButton.icon(
                        onPressed: _showCart,
                        icon: const Icon(Icons.shopping_bag_outlined),
                        label: Text('View cart · $_cartCount items · ${_money(_cartTotal)}'),
                      ),
                    )),
                ]),
      ),
    );
  }

  Widget _photoPlaceholder() => Container(
    color: Theme.of(context).colorScheme.surfaceContainerHighest,
    child: const Center(child: Icon(Icons.restaurant_menu, size: 44)),
  );
}

class _KioskMetricRow extends StatelessWidget {
  const _KioskMetricRow({required this.label, required this.value});
  final String label;
  final String value;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 5),
    child: Row(children: [
      Expanded(child: Text(label)),
      Text(value, style: const TextStyle(fontWeight: FontWeight.w800)),
    ]),
  );
}

class _KioskCustomizeDialog extends StatefulWidget {
  const _KioskCustomizeDialog({
    required this.item,
    required this.groups,
    required this.options,
  });

  final MenuItem item;
  final List<MenuModifierGroup> groups;
  final Map<String, List<MenuModifierOption>> options;

  @override
  State<_KioskCustomizeDialog> createState() => _KioskCustomizeDialogState();
}

class _KioskCustomizeDialogState extends State<_KioskCustomizeDialog> {
  final Map<String, List<MenuModifierOption>> _selected = {};
  final _notes = TextEditingController();
  String? _validation;

  @override
  void initState() {
    super.initState();
    for (final group in widget.groups) {
      _selected[group.id] = [];
    }
  }

  @override
  void dispose() {
    _notes.dispose();
    super.dispose();
  }

  void _submit() {
    for (final group in widget.groups) {
      final count = _selected[group.id]!.length;
      if (count < group.selectionMin || count > group.selectionMax) {
        setState(() => _validation =
          '${group.name}: select ${group.selectionMin}–${group.selectionMax} option(s).');
        return;
      }
    }
    final chosen = _selected.values.expand((values) => values).toList();
    Navigator.pop(context, {
      'ids': chosen.map((option) => option.id).toList(),
      'names': chosen.map((option) => option.name).toList(),
      'price': chosen.fold<int>(0, (sum, option) => sum + option.priceDeltaPaise),
      'notes': _notes.text.trim(),
    });
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: Text('Customize ${widget.item.name}'),
    content: SizedBox(
      width: 480,
      child: SingleChildScrollView(child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          for (final group in widget.groups) ...[
            Text(group.name, style: Theme.of(context).textTheme.titleSmall),
            Text(group.selectionMin == group.selectionMax
              ? 'Select ${group.selectionMin}'
              : 'Select ${group.selectionMin}–${group.selectionMax}'),
            for (final option in widget.options[group.id] ?? const <MenuModifierOption>[])
              CheckboxListTile(
                contentPadding: EdgeInsets.zero,
                title: Text(option.name),
                subtitle: Text(option.priceDeltaPaise == 0
                  ? 'No extra charge'
                  : '+₹${(option.priceDeltaPaise / 100).toStringAsFixed(2)}'),
                value: _selected[group.id]!.any((value) => value.id == option.id),
                onChanged: (checked) => setState(() {
                  if (checked == true) {
                    if (_selected[group.id]!.length < group.selectionMax) {
                      _selected[group.id]!.add(option);
                    }
                  } else {
                    _selected[group.id]!.removeWhere((value) => value.id == option.id);
                  }
                }),
              ),
            const Divider(),
          ],
          TextField(
            controller: _notes,
            maxLines: 2,
            decoration: const InputDecoration(
              labelText: 'Ingredient preferences / special instructions',
              hintText: 'e.g. no onion, less spicy',
            ),
          ),
          if (_validation != null)
            Padding(padding: const EdgeInsets.only(top: 8),
              child: Text(_validation!, style: TextStyle(color: Theme.of(context).colorScheme.error))),
        ],
      )),
    ),
    actions: [
      TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
      FilledButton(onPressed: _submit, child: const Text('Add to cart')),
    ],
  );
}
