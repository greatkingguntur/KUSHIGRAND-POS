// ignore_for_file: prefer_interpolation_to_compose_strings
// ignore: deprecated_member_use
import 'package:flutter/material.dart';

import '../widgets/pos_responsive.dart';
import '../data/app_database.dart';
import '../data/auth_repository.dart';
import '../data/dining_table_repository.dart';
import 'billing_page.dart';

class DiningTablesPage extends StatefulWidget {
  DiningTablesPage({
    super.key,
    required this.actor,
    DiningTableRepository? repository,
  }) : repository = repository ?? DiningTableRepository(AppDatabase.instance);

  final AuthSession actor;
  final DiningTableRepository repository;

  @override
  State<DiningTablesPage> createState() => _DiningTablesPageState();
}

class _DiningTablesPageState extends State<DiningTablesPage> with SingleTickerProviderStateMixin {
  DiningTableRepository get repository => widget.repository;
  late final TabController tabs;
  List<Map<String, Object?>> tables = [];
  List<Map<String, Object?>> sections = [];
  List<Map<String, Object?>> reservations = [];
  List<Map<String, Object?>> servers = [];
  String? sectionId;
  bool loading = true;
  String? error;

  bool get canManage => widget.actor.can(PosPermission.manageTables);

  @override
  void initState() {
    super.initState();
    tabs = TabController(length: 3, vsync: this);
    refresh();
  }

  @override
  void dispose() { tabs.dispose(); super.dispose(); }

  Future<void> refresh({bool showLoading = true}) async {
    // Keep the current controls mounted during filter changes. Removing the
    // DropdownButtonFormField while its popup route is closing can leave
    // inherited-widget dependents attached to a deactivated element.
    if (mounted && showLoading) {
      setState(() { loading = true; error = null; });
    } else if (mounted) {
      setState(() { error = null; });
    }
    try {
      final results = await Future.wait([
        repository.getSections(actor: widget.actor),
        repository.getTables(actor: widget.actor, sectionId: sectionId),
        repository.getReservations(actor: widget.actor),
        repository.getAssignableServers(actor: widget.actor),
      ]);
      if (mounted) {
        setState(() {
          sections = results[0]; tables = results[1]; reservations = results[2]; servers = results[3]; loading = false;
        });
      }
    } catch (e) {
      if (mounted) setState(() { error = e.toString(); loading = false; });
    }
  }

  (double, double) _nextFloorPlanPosition({String? targetSectionId}) {
    final occupied = tables.where((t) =>
      (t['section_id'] as String? ?? 'default-main-floor') ==
      (targetSectionId ?? 'default-main-floor')).map((t) => (
        (t['position_x'] as num?)?.toDouble() ?? 0,
        (t['position_y'] as num?)?.toDouble() ?? 0,
      )).toList();

    // New tables use a spaced grid rather than sharing the default (0, 0)
    // position. Keep coordinates normalized so the floor plan remains
    // responsive and can expand its canvas when more rows are needed.
    for (var row = 0; row < 100; row++) {
      for (var column = 0; column < 4; column++) {
        final x = 0.06 + column * 0.22;
        final y = 0.06 + row * 0.18;
        if (y > 0.94) break;
        final overlaps = occupied.any((point) =>
          (point.$1 - x).abs() < 0.12 && (point.$2 - y).abs() < 0.12);
        if (!overlaps) return (x, y);
      }
    }
    // A full normalized grid is exceptionally large; preserve a valid
    // position and let the user reposition it with the floor-plan drag UI.
    return (0.06, 0.06);
  }

  Future<void> editTable({Map<String, Object?>? table}) async {
    final targetSectionId = table?['section_id'] as String? ??
      sectionId ?? (sections.isEmpty ? 'default-main-floor' : sections.first['id'] as String);
    final initialPosition = table == null
      ? _nextFloorPlanPosition(targetSectionId: targetSectionId)
      : (
          (table['position_x'] as num?)?.toDouble() ?? 0.06,
          (table['position_y'] as num?)?.toDouble() ?? 0.06,
        );
    final result = await showDialog<_TableForm>(context: context,
      builder: (_) => _TableEditor(table: table, sections: sections,
        initialX: initialPosition.$1, initialY: initialPosition.$2));
    if (!mounted || result == null) return;
    try {
      await repository.saveTable(actor: widget.actor, id: table?['id'] as String?,
        name: result.name, capacity: result.capacity, sectionId: result.sectionId,
        shape: result.shape, positionX: result.x, positionY: result.y,
        assignedServerUserId: table?['assigned_server_user_id'] as String?);
      await refresh();
    } catch (e) { _message(e); }
  }

  Future<void> deleteTable(Map<String, Object?> table) async {
    final confirmed = await showDialog<bool>(context: context, builder: (dialogContext) => AlertDialog(
      title: const Text('Delete dining table?'),
      content: Text('Delete ${table['name']}? Tables with active orders or reservations cannot be deleted.'),
      actions: [
        TextButton(onPressed: () => Navigator.pop(dialogContext, false), child: const Text('Cancel')),
        FilledButton(onPressed: () => Navigator.pop(dialogContext, true), child: const Text('Delete')),
      ],
    ));
    if (confirmed != true || !mounted) return;
    try {
      await repository.deleteTable(actor: widget.actor, tableId: table['id'] as String);
      await refresh();
      _message('Table deleted.');
    } catch (e) { _message(e); }
  }

  Future<void> bulkCreateTables() async {
    final result = await showDialog<_BulkTableForm>(context: context,
      builder: (_) => _BulkTableEditor(sections: sections, initialSectionId: sectionId));
    if (!mounted || result == null) return;
    final generated = <Map<String, Object?>>[];
    for (var row = 0; row < result.rows; row++) {
      for (var column = 0; column < result.columns; column++) {
        final number = result.startNumber + row * result.columns + column;
        generated.add({
          'name': '${result.prefix}${number.toString().padLeft(result.padding, '0')}',
          'capacity': result.capacity, 'section_id': result.sectionId,
          'shape': result.shape,
          'position_x': result.startX + column * result.spacingX,
          'position_y': result.startY + row * result.spacingY,
        });
      }
    }
    try {
      final count = await repository.createTablesBulk(actor: widget.actor, tables: generated);
      await refresh();
      if (mounted) _message('Created $count tables successfully.');
    } catch (e) { _message(e); }
  }

  Future<void> addSection() async {
    final controller = TextEditingController();
    final name = await showDialog<String>(context: context, builder: (context) => AlertDialog(
      title: const Text('Add floor or section'),
      content: TextField(controller: controller, autofocus: true, decoration: const InputDecoration(labelText: 'Name')),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
        FilledButton(onPressed: () => Navigator.pop(context, controller.text), child: const Text('Save')),
      ],
    ));
    controller.dispose();
    if (name == null || name.trim().isEmpty) return;
    try { await repository.saveSection(actor: widget.actor, name: name); await refresh(); }
    catch (e) { _message(e); }
  }

  Future<void> addReservation() async {
    final result = await showDialog<_ReservationForm>(context: context, builder: (_) => _ReservationEditor(tables: tables));
    if (!mounted || result == null) return;
    try {
      await repository.createReservation(actor: widget.actor,
        idempotencyKey: 'reservation-ui-${DateTime.now().microsecondsSinceEpoch}',
        guestName: result.guest, guestPhone: result.phone, partySize: result.partySize,
        reservationAt: result.at, durationMinutes: result.duration, tableIds: result.tableIds, notes: result.notes);
      await refresh();
    } catch (e) { _message(e); }
  }

  void _message(Object e) {
    if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(e.toString())));
  }

  Future<String?> _chooseServer(String? current) async {
    return showDialog<String>(context: context, builder: (context) => SimpleDialog(
      title: const Text('Assign server'),
      children: [
        SimpleDialogOption(onPressed: () => Navigator.pop(context, '__none__'), child: const Text('Unassigned')),
        for (final server in servers)
          SimpleDialogOption(onPressed: () => Navigator.pop(context, server['id'] as String),
            child: Text(server['display_name'] as String)),
      ],
    )).then((value) => value ?? '__cancel__');
  }

  String _state(Map<String, Object?> table) {
    if (table['is_active'] != 1) return 'Inactive';
    if (table['active_order_id'] != null) {
      return table['payment_status'] == 'paid' ? 'Payment received • Service pending' : 'Occupied';
    }
    if (table['reservation_id'] != null) return table['reservation_status'] == 'seated' ? 'Seated • ${table['reserved_guest']}' : 'Reserved • ${table['reserved_guest']}';
    switch (table['operational_status']) {
      case 'cleaning': return 'Cleaning';
      case 'blocked': return 'Blocked';
      default: return 'Available';
    }
  }

  Color _stateColor(BuildContext context, String value) {
    if (value == 'Available') return Colors.green;
    if (value == 'Cleaning' || value == 'Blocked' || value == 'Inactive') return Colors.orange;
    if (value.startsWith('Reserved')) return Colors.blue;
    return Theme.of(context).colorScheme.primary;
  }

  @override
  Widget build(BuildContext context) {
    if (!widget.actor.can(PosPermission.viewTables)) {
      return const Center(child: Text('You do not have permission to view dining tables.'));
    }
    final available = tables.where((t) => _state(t) == 'Available').length;
    final occupied = tables.where((t) => _state(t) == 'Occupied' || _state(t).startsWith('Payment received')).length;
    final reserved = tables.where((t) => _state(t).startsWith('Reserved')).length;
    return Scaffold(
      backgroundColor: Colors.transparent,
      floatingActionButton: canManage ? FloatingActionButton.extended(
        onPressed: () => editTable(), icon: const Icon(Icons.add), label: const Text('Add table')) : null,
      body: loading ? const Center(child: CircularProgressIndicator())
        : error != null ? Center(child: Text(error!))
        : RefreshIndicator(onRefresh: refresh, child: ListView(
          physics: const AlwaysScrollableScrollPhysics(),
          padding: EdgeInsets.all(PosResponsive.pagePadding(context)),
          children: [
            Row(children: [
              Expanded(child: Text('Table management', style: Theme.of(context).textTheme.headlineSmall?.copyWith(fontWeight: FontWeight.bold))),
              IconButton(tooltip: 'Refresh tables', onPressed: refresh, icon: const Icon(Icons.refresh)),
              if (canManage) IconButton(tooltip: 'Bulk create tables', onPressed: bulkCreateTables, icon: const Icon(Icons.grid_on)),
              if (canManage) IconButton(tooltip: 'Add floor or section', onPressed: addSection, icon: const Icon(Icons.layers_outlined)),
            ]),
            const SizedBox(height: 12),
            Wrap(spacing: 8, runSpacing: 8, children: [
              _CountPill(label: 'Available', count: available, color: Colors.green),
              _CountPill(label: 'Occupied', count: occupied, color: Theme.of(context).colorScheme.primary),
              _CountPill(label: 'Reserved', count: reserved, color: Colors.blue),
              _CountPill(label: 'Total', count: tables.length, color: Colors.blueGrey),
            ]),
            const SizedBox(height: 12),
            DropdownButtonFormField<String?>(
              initialValue: sectionId,
              decoration: const InputDecoration(labelText: 'Floor / section', border: OutlineInputBorder()),
              items: [
                const DropdownMenuItem<String?>(value: null, child: Text('All floors')),
                ...sections.map((s) => DropdownMenuItem<String?>(value: s['id'] as String, child: Text(s['name'] as String))),
              ],
              onChanged: (value) {
                setState(() => sectionId = value);
                refresh(showLoading: false);
              },
            ),
            const SizedBox(height: 12),
            TabBar(controller: tabs, tabs: const [
              Tab(icon: Icon(Icons.grid_view), text: 'Grid'),
              Tab(icon: Icon(Icons.map_outlined), text: 'Floor plan'),
              Tab(icon: Icon(Icons.event_available), text: 'Reservations'),
            ]),
            SizedBox(height: 620, child: TabBarView(controller: tabs, children: [
              _buildGrid(context),
              _buildFloorPlan(context),
              _buildReservations(context),
            ])),
          ],
        )),
    );
  }

  Widget _buildGrid(BuildContext context) {
    if (tables.isEmpty) return const Center(child: Text('No tables configured. Add a table to get started.'));
    return LayoutBuilder(builder: (context, constraints) {
      final columns = constraints.maxWidth >= 900 ? 4 : constraints.maxWidth >= 560 ? 3 : constraints.maxWidth >= 360 ? 2 : 1;
      return GridView.builder(
        padding: const EdgeInsets.only(top: 12, bottom: 90),
        gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
          crossAxisCount: columns, crossAxisSpacing: 10, mainAxisSpacing: 10, childAspectRatio: 1.35),
        itemCount: tables.length,
        itemBuilder: (context, index) => _tableCard(context, tables[index]),
      );
    });
  }

  Widget _buildFloorPlan(BuildContext context) {
    if (tables.isEmpty) return const Center(child: Text('Add tables to place them on the floor plan.'));
    return LayoutBuilder(builder: (context, constraints) {
      const cardWidth = 120.0;
      const cardHeight = 112.0;
      const horizontalInset = 12.0;
      const verticalInset = 24.0;
      // Floor-plan coordinates are normalized (0..1). On a narrow device,
      // applying those coordinates directly to the viewport compresses the
      // spacing until 120px table cards overlap. Expand the scrollable canvas
      // to preserve a minimum physical gap between every distinct grid column
      // and row, regardless of the device width.
      double minimumPositiveGap(String axis) {
        final positions = tables
            .map((table) => ((table[axis] as num?)?.toDouble() ?? 0).clamp(0.0, 1.0))
            .toSet()
            .toList()
          ..sort();
        var gap = double.infinity;
        for (var i = 1; i < positions.length; i++) {
          final difference = positions[i] - positions[i - 1];
          if (difference > 0) gap = gap < difference ? gap : difference;
        }
        return gap;
      }

      const minimumGap = 16.0;
      final gapX = minimumPositiveGap('position_x');
      final gapY = minimumPositiveGap('position_y');
      final requiredUsableWidth = gapX.isFinite ? (cardWidth + minimumGap) / gapX : 0.0;
      final requiredUsableHeight = gapY.isFinite ? (cardHeight + minimumGap) / gapY : 0.0;
      final canvasWidth = (constraints.maxWidth).clamp(
        cardWidth + horizontalInset * 2,
        double.infinity,
      ).toDouble();
      final canvasHeight = (constraints.maxHeight).clamp(
        cardHeight + verticalInset * 2,
        double.infinity,
      ).toDouble();
      final contentWidth = canvasWidth > requiredUsableWidth + cardWidth + horizontalInset * 2
          ? canvasWidth
          : requiredUsableWidth + cardWidth + horizontalInset * 2;
      final contentHeight = canvasHeight > requiredUsableHeight + cardHeight + verticalInset * 2
          ? canvasHeight
          : requiredUsableHeight + cardHeight + verticalInset * 2;
      final usableWidth = contentWidth - cardWidth - horizontalInset * 2;
      final usableHeight = contentHeight - cardHeight - verticalInset * 2;
      return SingleChildScrollView(
        child: SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: SizedBox(
            width: contentWidth,
            height: contentHeight,
            child: DragTarget<Map<String, Object?>>(onWillAcceptWithDetails: (_) => true,
        builder: (context, candidates, rejected) => Stack(children: [
          Positioned.fill(child: Container(
            margin: const EdgeInsets.only(top: 12, bottom: 12),
            decoration: BoxDecoration(border: Border.all(color: Theme.of(context).dividerColor),
              borderRadius: BorderRadius.circular(14),
              color: Theme.of(context).colorScheme.surfaceContainerLow),
            child: const Center(child: Text('Floor plan • Drag tables to reposition them')),
          )),
          for (final table in tables)
            Positioned(
              left: horizontalInset + ((table['position_x'] as num?)?.toDouble() ?? 0).clamp(0.0, 1.0) * usableWidth,
              top: verticalInset + ((table['position_y'] as num?)?.toDouble() ?? 0).clamp(0.0, 1.0) * usableHeight,
              width: cardWidth,
              height: cardHeight,
              child: Draggable<Map<String, Object?>>(
                data: table,
                feedback: Material(color: Colors.transparent,
                  child: SizedBox(width: cardWidth, height: cardHeight, child: _tableCard(context, table, compact: true))),
                childWhenDragging: Opacity(opacity: 0.25,
                  child: SizedBox(width: cardWidth, height: cardHeight, child: _tableCard(context, table, compact: true))),
                onDragEnd: (details) async {
                  if (!details.wasAccepted || !canManage) return;
                  // Use the active layout context rather than retaining a GlobalKey into
                  // the TabBarView subtree. This keeps drag geometry tied to the
                  // currently mounted floor-plan layout.
                  final box = context.findRenderObject() as RenderBox?;
                  if (box == null || usableWidth <= 0 || usableHeight <= 0) return;
                  final local = box.globalToLocal(details.offset + const Offset(cardWidth / 2, cardHeight / 2));
                  if (!box.size.contains(local)) return;
                  final px = ((local.dx - horizontalInset - cardWidth / 2) / usableWidth).clamp(0.0, 1.0).toDouble();
                  final py = ((local.dy - verticalInset - cardHeight / 2) / usableHeight).clamp(0.0, 1.0).toDouble();
                  try {
                    await repository.saveTable(actor: widget.actor, id: table['id'] as String,
                      name: table['name'] as String, capacity: table['capacity'] as int,
                      sectionId: table['section_id'] as String?, shape: table['shape'] as String? ?? 'rectangle',
                      positionX: px, positionY: py, assignedServerUserId: table['assigned_server_user_id'] as String?);
                    await refresh();
                  } catch (e) { _message(e); }
                },
                child: SizedBox(width: cardWidth, height: cardHeight, child: _tableCard(context, table, compact: true)),
              ),
            ),
        ]),
            ),
          ),
        ),
      );
    });
  }

  Widget _tableCard(BuildContext context, Map<String, Object?> table, {bool compact = false}) {
    final state = _state(table), color = _stateColor(context, state);
    return Card(child: InkWell(
      onTap: () async { if ((_state(table) == 'Available' || _state(table).startsWith('Seated')) && widget.actor.can(PosPermission.takeOrders)) { await Navigator.of(context).push(MaterialPageRoute(builder: (_) => BillingPage(actor: widget.actor, initialTableId: table['id'] as String))); await refresh(); } else if (canManage) { await editTable(table: table); } },
      borderRadius: BorderRadius.circular(12),
      child: Padding(padding: EdgeInsets.all(compact ? 8 : 10), child: Column(
        mainAxisAlignment: MainAxisAlignment.center, crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(children: [
            Icon(table['shape'] == 'round' ? Icons.circle_outlined : Icons.table_restaurant, color: color, size: compact ? 18 : 22),
            const Spacer(),
            if (canManage) IconButton(
              tooltip: 'Delete table',
              visualDensity: VisualDensity.compact,
              padding: EdgeInsets.zero,
              constraints: const BoxConstraints(minWidth: 32, minHeight: 32),
              color: Theme.of(context).colorScheme.error,
              onPressed: () => deleteTable(table),
              icon: const Icon(Icons.delete_outline, size: 20),
            ),
            if (canManage) PopupMenuButton<String>(
              padding: EdgeInsets.zero,
              onSelected: (value) async {
                try {
                  if (value == 'edit') { await editTable(table: table); return; }
                  if (value == 'delete') { await deleteTable(table); return; }
                  if (value == 'assign_server') { final selected = await _chooseServer(table['assigned_server_user_id'] as String?); if (selected != '__cancel__') await repository.assignServer(actor: widget.actor, tableId: table['id'] as String, serverUserId: selected == '__none__' ? null : selected); await refresh(); return; }
                  if (value == 'merge') { final target = await showDialog<String>(context: context, builder: (_) => _MergeDialog(tables: tables.where((t) => t['id'] != table['id'] && t['merge_group_id'] == null).toList())); if (target != null) await repository.mergeTables(actor: widget.actor, primaryTableId: table['id'] as String, tableIds: [table['id'] as String, target]); await refresh(); return; }
                  if (value == 'split') { await repository.splitTableGroup(actor: widget.actor, tableId: table['id'] as String); await refresh(); return; }
                  if (value == 'transfer') {
                    final target = await showDialog<String>(context: context, builder: (_) => _TransferDialog(
                      source: table['id'] as String, available: tables.where((t) => t['id'] != table['id'] && _state(t) == 'Available').toList()));
                    if (target != null) await repository.transferActiveOrder(actor: widget.actor, fromTableId: table['id'] as String, toTableId: target);
                  } else {
                    await repository.setOperationalStatus(actor: widget.actor, tableId: table['id'] as String, status: value);
                  }
                  await refresh();
                } catch (e) { _message(e); }
              },
              itemBuilder: (_) => [
                const PopupMenuItem(value: 'edit', child: Text('Edit table / position')),
                const PopupMenuItem(value: 'delete', child: Text('Delete table')),
                const PopupMenuItem(value: 'assign_server', child: Text('Assign server')),
                if (table['merge_group_id'] == null) const PopupMenuItem(value: 'merge', child: Text('Merge with another table')),
                if (table['merge_group_id'] != null) const PopupMenuItem(value: 'split', child: Text('Split merged tables')),
                if (table['active_order_id'] != null) const PopupMenuItem(value: 'transfer', child: Text('Transfer active order')),
                const PopupMenuItem(value: 'ready', child: Text('Mark available / cleaned')),
                const PopupMenuItem(value: 'cleaning', child: Text('Mark cleaning')),
                const PopupMenuItem(value: 'blocked', child: Text('Block table')),
              ],
            ),
          ]),
          const Spacer(),
          Text(table['name'] as String, maxLines: 1, overflow: TextOverflow.ellipsis,
            style: Theme.of(context).textTheme.titleMedium?.copyWith(fontWeight: FontWeight.bold)),
          Text('${table['capacity']} seats', style: Theme.of(context).textTheme.bodySmall),
          if (table['assigned_server_name'] != null) Text('Server: ${table['assigned_server_name']}', maxLines: 1, overflow: TextOverflow.ellipsis, style: Theme.of(context).textTheme.bodySmall),
          if (table['merge_group_id'] != null) const Text('Merged seating', style: TextStyle(fontSize: 10)),
          if (!compact) Text(state, maxLines: 1, overflow: TextOverflow.ellipsis,
            style: TextStyle(color: color, fontWeight: FontWeight.w600, fontSize: 11)),
        ],
      )),
    ));
  }

  Widget _buildReservations(BuildContext context) {
    return Column(children: [
      if (canManage) Align(alignment: Alignment.centerRight, child: FilledButton.icon(
        onPressed: addReservation, icon: const Icon(Icons.add), label: const Text('New reservation'))),
      Expanded(child: reservations.isEmpty ? const Center(child: Text('No upcoming reservations.'))
        : ListView.separated(
          padding: const EdgeInsets.only(top: 8, bottom: 80), itemCount: reservations.length,
          separatorBuilder: (_, __) => const Divider(height: 1),
          itemBuilder: (context, index) {
            final r = reservations[index];
            final at = DateTime.fromMillisecondsSinceEpoch(r['reservation_at_utc_ms'] as int).toLocal();
            return ListTile(
              leading: const CircleAvatar(child: Icon(Icons.event)),
              title: Text('${r['guest_name']} • ${r['party_size']} guests'),
              subtitle: Text('${at.day.toString().padLeft(2,'0')}/${at.month.toString().padLeft(2,'0')} ${at.hour.toString().padLeft(2,'0')}:${at.minute.toString().padLeft(2,'0')} • ${(r['table_name'] as String?)?.isNotEmpty == true ? r['table_name'] : 'Unassigned'} • ${r['status']}'),
              trailing: canManage && ['booked', 'seated'].contains(r['status']) ? PopupMenuButton<String>(
                onSelected: (status) async {
                  try { await repository.updateReservationStatus(actor: widget.actor, reservationId: r['id'] as String, status: status); await refresh(); }
                  catch (e) { _message(e); }
                },
                itemBuilder: (_) => r['status'] == 'seated' ? const [
                  PopupMenuItem(value: 'completed', child: Text('Mark completed')),
                ] : const [
                  PopupMenuItem(value: 'seated', child: Text('Mark seated')),
                  PopupMenuItem(value: 'cancelled', child: Text('Cancel')),
                  PopupMenuItem(value: 'no_show', child: Text('Mark no-show')),
                ],
              ) : null,
            );
          },
        )),
    ]);
  }
}

class _CountPill extends StatelessWidget {
  const _CountPill({required this.label, required this.count, required this.color});
  final String label; final int count; final Color color;
  @override
  Widget build(BuildContext context) => Chip(
    avatar: CircleAvatar(backgroundColor: color, radius: 5),
    label: Text('$label: $count'),
  );
}

class _TableForm {
  const _TableForm(this.name, this.capacity, this.sectionId, this.shape, this.x, this.y);
  final String name; final int capacity; final String? sectionId; final String shape; final double x; final double y;
}

class _TableEditor extends StatefulWidget {
  const _TableEditor({this.table, required this.sections, required this.initialX, required this.initialY});
  final Map<String, Object?>? table; final List<Map<String, Object?>> sections;
  final double initialX, initialY;
  @override State<_TableEditor> createState() => _TableEditorState();
}
class _TableEditorState extends State<_TableEditor> {
  late final TextEditingController name, capacity, x, y;
  String? section; String shape = 'rectangle';
  @override void initState() {
    super.initState();
    final t = widget.table;
    name = TextEditingController(text: t?['name'] as String? ?? '');
    capacity = TextEditingController(text: (t?['capacity'] as int? ?? 2).toString());
    x = TextEditingController(text: ((t?['position_x'] as num?)?.toDouble() ?? widget.initialX).toString());
    y = TextEditingController(text: ((t?['position_y'] as num?)?.toDouble() ?? widget.initialY).toString());
    section = t?['section_id'] as String? ?? (widget.sections.isEmpty ? null : widget.sections.first['id'] as String);
    shape = t?['shape'] as String? ?? 'rectangle';
  }
  @override void dispose() { name.dispose(); capacity.dispose(); x.dispose(); y.dispose(); super.dispose(); }
  @override Widget build(BuildContext context) => AlertDialog(
    title: Text(widget.table == null ? 'Add dining table' : 'Edit dining table'),
    content: SingleChildScrollView(child: Column(mainAxisSize: MainAxisSize.min, children: [
      TextField(controller: name, decoration: const InputDecoration(labelText: 'Table name')),
      TextField(controller: capacity, keyboardType: TextInputType.number, decoration: const InputDecoration(labelText: 'Seating capacity')),
      DropdownButtonFormField<String>(initialValue: section, decoration: const InputDecoration(labelText: 'Floor / section'),
        items: widget.sections.map((s) => DropdownMenuItem(value: s['id'] as String, child: Text(s['name'] as String))).toList(),
        onChanged: (v) => setState(() => section = v)),
      DropdownButtonFormField<String>(initialValue: shape, decoration: const InputDecoration(labelText: 'Shape'),
        items: const [DropdownMenuItem(value: 'rectangle', child: Text('Rectangle')), DropdownMenuItem(value: 'round', child: Text('Round')), DropdownMenuItem(value: 'square', child: Text('Square'))],
        onChanged: (v) => setState(() => shape = v ?? 'rectangle')),
      Row(children: [
        Expanded(child: TextField(controller: x, keyboardType: const TextInputType.numberWithOptions(decimal: true), decoration: const InputDecoration(labelText: 'Floor X (0–1)'))),
        const SizedBox(width: 8),
        Expanded(child: TextField(controller: y, keyboardType: const TextInputType.numberWithOptions(decimal: true), decoration: const InputDecoration(labelText: 'Floor Y (0–1)'))),
      ]),
    ])),
    actions: [
      TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
      FilledButton(onPressed: () {
        final c = int.tryParse(capacity.text), px = double.tryParse(x.text), py = double.tryParse(y.text);
        if (name.text.trim().isEmpty || c == null || c < 1 || px == null || py == null || px < 0 || px > 1 || py < 0 || py > 1) return;
        Navigator.pop(context, _TableForm(name.text.trim(), c, section, shape, px, py));
      }, child: const Text('Save')),
    ],
  );
}

class _ReservationForm {
  const _ReservationForm(this.guest, this.phone, this.partySize, this.at, this.duration, this.tableIds, this.notes);
  final String guest; final String? phone; final int partySize; final DateTime at; final int duration; final List<String> tableIds; final String? notes;
}
class _ReservationEditor extends StatefulWidget {
  const _ReservationEditor({required this.tables});
  final List<Map<String, Object?>> tables;
  @override State<_ReservationEditor> createState() => _ReservationEditorState();
}
class _ReservationEditorState extends State<_ReservationEditor> {
  final guest = TextEditingController(), phone = TextEditingController(), party = TextEditingController(text: '2'), notes = TextEditingController();
  DateTime at = DateTime.now().add(const Duration(hours: 1)); final Set<String> selectedTableIds = {}; int duration = 90;
  @override void dispose() { guest.dispose(); phone.dispose(); party.dispose(); notes.dispose(); super.dispose(); }
  @override Widget build(BuildContext context) => AlertDialog(
    title: const Text('New reservation'),
    content: SingleChildScrollView(child: Column(mainAxisSize: MainAxisSize.min, children: [
      TextField(controller: guest, decoration: const InputDecoration(labelText: 'Guest name')),
      TextField(controller: phone, keyboardType: TextInputType.phone, decoration: const InputDecoration(labelText: 'Phone')),
      TextField(controller: party, keyboardType: TextInputType.number, decoration: const InputDecoration(labelText: 'Party size'), onChanged: (_) => setState(() {})),
      ListTile(contentPadding: EdgeInsets.zero, title: const Text('Reservation time'), subtitle: Text(at.toLocal().toString()),
        trailing: IconButton(icon: const Icon(Icons.edit_calendar), onPressed: () async {
          final date = await showDatePicker(context: context, initialDate: at, firstDate: DateTime.now(), lastDate: DateTime.now().add(const Duration(days: 365)));
          if (date == null || !context.mounted) return;
          final time = await showTimePicker(context: context, initialTime: TimeOfDay.fromDateTime(at));
          if (time != null && mounted) {
            setState(() => at = DateTime(date.year, date.month, date.day, time.hour, time.minute));
          }
        })),
      Align(alignment: Alignment.centerLeft, child: Text(
        selectedTableIds.isEmpty ? 'Tables (optional — assign later)' :
          'Selected capacity: ${widget.tables.where((t) => selectedTableIds.contains(t['id'])).fold<int>(0, (sum, t) => sum + (t['capacity'] as int))} seats',
        style: Theme.of(context).textTheme.titleSmall)),
      const SizedBox(height: 4),
      if (selectedTableIds.isEmpty) const Align(alignment: Alignment.centerLeft, child: Text('Select one or more tables to reserve them together.')),
      ...widget.tables.map((table) {
        final id = table['id'] as String;
        return CheckboxListTile(
          contentPadding: EdgeInsets.zero, dense: true,
          value: selectedTableIds.contains(id),
          title: Text(table['name'] as String),
          subtitle: Text('${table['capacity']} seats'),
          onChanged: (checked) => setState(() {
            if (checked == true) { selectedTableIds.add(id); } else { selectedTableIds.remove(id); }
          }),
        );
      }),
      if (selectedTableIds.isNotEmpty) Align(alignment: Alignment.centerLeft, child: Text(
        'Remaining capacity: ${widget.tables.where((t) => selectedTableIds.contains(t['id'])).fold<int>(0, (sum, t) => sum + (t['capacity'] as int)) - (int.tryParse(party.text) ?? 0)} seats',
        style: TextStyle(color: widget.tables.where((t) => selectedTableIds.contains(t['id'])).fold<int>(0, (sum, t) => sum + (t['capacity'] as int)) >= (int.tryParse(party.text) ?? 0) ? Colors.green : Colors.orange))),

      TextField(controller: notes, decoration: const InputDecoration(labelText: 'Notes')),
    ])),
    actions: [
      TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
      FilledButton(onPressed: () {
        final count = int.tryParse(party.text);
        if (guest.text.trim().isEmpty || count == null || count < 1) return;
        Navigator.pop(context, _ReservationForm(guest.text.trim(), phone.text.trim().isEmpty ? null : phone.text.trim(), count, at, duration, selectedTableIds.toList(), notes.text.trim()));
      }, child: const Text('Save reservation')),
    ],
  );
}

class _MergeDialog extends StatelessWidget {
  const _MergeDialog({required this.tables});
  final List<Map<String, Object?>> tables;
  @override Widget build(BuildContext context) => AlertDialog(
    title: const Text('Merge tables'),
    content: tables.isEmpty ? const Text('No other unmerged table is available.')
      : SizedBox(width: 320, child: ListView(shrinkWrap: true, children: [
        for (final table in tables) ListTile(title: Text(table['name'] as String),
          subtitle: Text(table['capacity'].toString() + ' seats'),
          onTap: () => Navigator.pop(context, table['id'] as String)),
      ])),
    actions: [TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel'))],
  );
}

class _TransferDialog extends StatelessWidget {
  const _TransferDialog({required this.source, required this.available});
  final String source; final List<Map<String, Object?>> available;
  @override Widget build(BuildContext context) => AlertDialog(
    title: const Text('Transfer active order'),
    content: available.isEmpty ? const Text('No available destination tables.')
      : SizedBox(width: 360, child: ListView(shrinkWrap: true, children: [
        for (final table in available) ListTile(
          subtitle: Text(table['capacity'].toString() + ' seats'),
          onTap: () => Navigator.pop(context, table['id'] as String),
        ),
      ])),
    actions: [TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel'))],
  );
}

class _BulkTableForm {
  const _BulkTableForm({required this.rows, required this.columns, required this.prefix,
    required this.startNumber, required this.padding, required this.capacity,
    required this.sectionId, required this.shape, required this.startX, required this.startY,
    required this.spacingX, required this.spacingY});
  final int rows, columns, startNumber, padding, capacity;
  final String prefix, shape;
  final String? sectionId;
  final double startX, startY, spacingX, spacingY;
}

class _BulkTableEditor extends StatefulWidget {
  const _BulkTableEditor({required this.sections, this.initialSectionId});
  final List<Map<String, Object?>> sections;
  final String? initialSectionId;
  @override State<_BulkTableEditor> createState() => _BulkTableEditorState();
}

class _BulkTableEditorState extends State<_BulkTableEditor> {
  final rows = TextEditingController(text: '3');
  final columns = TextEditingController(text: '5');
  final start = TextEditingController(text: 'T01');
  final capacity = TextEditingController(text: '2');
  final startX = TextEditingController(text: '0.10');
  final startY = TextEditingController(text: '0.15');
  final spacingX = TextEditingController(text: '0.20');
  final spacingY = TextEditingController(text: '0.35');
  String? sectionId;
  String shape = 'square';
  String? error;
  @override void initState() { super.initState(); sectionId = widget.initialSectionId ?? (widget.sections.isEmpty ? null : widget.sections.first['id'] as String); }
  @override void dispose() {
    rows.dispose(); columns.dispose(); start.dispose(); capacity.dispose();
    startX.dispose(); startY.dispose(); spacingX.dispose(); spacingY.dispose(); super.dispose();
  }
  @override Widget build(BuildContext context) {
    final r = int.tryParse(rows.text) ?? 0, c = int.tryParse(columns.text) ?? 0;
    return AlertDialog(
      title: const Text('Bulk create tables'),
      content: SizedBox(width: 440, child: SingleChildScrollView(child: Column(mainAxisSize: MainAxisSize.min, children: [
        Row(children: [
          Expanded(child: TextField(controller: rows, keyboardType: TextInputType.number, decoration: const InputDecoration(labelText: 'Rows'), onChanged: (_) => setState(() {}))),
          const SizedBox(width: 10),
          Expanded(child: TextField(controller: columns, keyboardType: TextInputType.number, decoration: const InputDecoration(labelText: 'Columns'), onChanged: (_) => setState(() {}))),
        ]),
        TextField(controller: start, decoration: const InputDecoration(labelText: 'Starting table (e.g. T01)')),
        TextField(controller: capacity, keyboardType: TextInputType.number, decoration: const InputDecoration(labelText: 'Seats per table')),
        DropdownButtonFormField<String?>(initialValue: sectionId, decoration: const InputDecoration(labelText: 'Floor / section'),
          items: [const DropdownMenuItem<String?>(value: null, child: Text('Main floor')),
            ...widget.sections.map((x) => DropdownMenuItem<String?>(value: x['id'] as String, child: Text(x['name'] as String)))],
          onChanged: (v) => setState(() => sectionId = v)),
        DropdownButtonFormField<String>(initialValue: shape, decoration: const InputDecoration(labelText: 'Table shape'),
          items: const [DropdownMenuItem(value: 'square', child: Text('Square')), DropdownMenuItem(value: 'rectangle', child: Text('Rectangle')), DropdownMenuItem(value: 'round', child: Text('Round'))],
          onChanged: (v) => setState(() => shape = v ?? 'square')),
        const SizedBox(height: 8),
        const Align(alignment: Alignment.centerLeft, child: Text('Floor plan start position')),
        Row(children: [
          Expanded(child: TextField(controller: startX, keyboardType: const TextInputType.numberWithOptions(decimal: true), decoration: const InputDecoration(labelText: 'Start X (0–1)'))),
          const SizedBox(width: 10),
          Expanded(child: TextField(controller: startY, keyboardType: const TextInputType.numberWithOptions(decimal: true), decoration: const InputDecoration(labelText: 'Start Y (0–1)'))),
        ]),
        const Align(alignment: Alignment.centerLeft, child: Text('Spacing between table positions')),
        Row(children: [
          Expanded(child: TextField(controller: spacingX, keyboardType: const TextInputType.numberWithOptions(decimal: true), decoration: const InputDecoration(labelText: 'X spacing'))),
          const SizedBox(width: 10),
          Expanded(child: TextField(controller: spacingY, keyboardType: const TextInputType.numberWithOptions(decimal: true), decoration: const InputDecoration(labelText: 'Y spacing'))),
        ]),
        const SizedBox(height: 8),
        Align(alignment: Alignment.centerLeft, child: Text('Preview: ${r > 0 && c > 0 ? r * c : 0} tables • ${r > 0 && c > 0 ? r : 0} rows × ${c > 0 ? c : 0} columns')),
        if (error != null) Align(alignment: Alignment.centerLeft, child: Text(error!, style: TextStyle(color: Theme.of(context).colorScheme.error))),
      ]))),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
        FilledButton.icon(onPressed: () {
          final match = RegExp(r'^(.*?)(\d+)$').firstMatch(start.text.trim());
          final rowCount = int.tryParse(rows.text), colCount = int.tryParse(columns.text);
          final seats = int.tryParse(capacity.text);
          final sx = double.tryParse(startX.text), sy = double.tryParse(startY.text);
          final dx = double.tryParse(spacingX.text), dy = double.tryParse(spacingY.text);
          String? problem;
          if (rowCount == null || colCount == null || rowCount < 1 || colCount < 1 || rowCount * colCount > 100) {
            problem = 'Enter 1–100 tables using valid rows and columns.';
          } else if (match == null) {
            problem = 'Starting table must end with a number, for example T01.';
          } else if (seats == null || seats < 1 || seats > 50) {
            problem = 'Seats per table must be between 1 and 50.';
          } else if (sx == null || sy == null || dx == null || dy == null || sx < 0 || sy < 0 || dx <= 0 || dy <= 0 ||
              sx + (colCount - 1) * dx > 1 || sy + (rowCount - 1) * dy > 1) {
            problem = 'Positions and spacing must keep every table within 0–1.';
          }
          if (problem != null) {
            setState(() => error = problem);
            return;
          }
          final digits = match!.group(2)!;
          Navigator.pop(context, _BulkTableForm(rows: rowCount!, columns: colCount!,
            prefix: match.group(1)!, startNumber: int.parse(digits), padding: digits.length,
            capacity: seats!, sectionId: sectionId, shape: shape, startX: sx!, startY: sy!,
            spacingX: dx!, spacingY: dy!));
        }, icon: const Icon(Icons.grid_on), label: const Text('Create tables')),
      ],
    );
  }
}
