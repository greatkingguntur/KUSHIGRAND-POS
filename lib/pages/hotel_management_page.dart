// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart' as sb;

import '../data/auth_repository.dart';
import '../data/app_database.dart';
import '../data/hotel_workspace_repository.dart';
import '../domain/hotel_dashboard_metrics.dart';
import 'hotel_native_workspace_page.dart';
import 'hotel_guest_crm_page.dart';
import 'hotel_guest_identity_vault_page.dart';
import 'hotel_room_service_page.dart';
import 'hotel_finance_page.dart';
import 'hotel_cash_drawer_page.dart';
import 'hotel_housekeeping_page.dart';
import 'hotel_operations_page.dart';
import 'hotel_laundry_vendors_page.dart';
import 'hotel_channel_manager_page.dart';
import 'hotel_reports_inventory_page.dart';
import 'hotel_guest_portal_page.dart';
import 'hotel_staff_admin_page.dart';

class HotelManagementPage extends StatefulWidget {
  const HotelManagementPage({super.key, required this.actor, this.onSwitch, this.onSignOut});
  final VoidCallback? onSwitch;
  final VoidCallback? onSignOut;
  final AuthSession actor;

  @override
  State<HotelManagementPage> createState() => _HotelManagementPageState();
}

class _HotelManagementPageState extends State<HotelManagementPage> {
  static const _workspaces = <_HotelWorkspace>[
    _HotelWorkspace('Staff, Roles & Property Administration', 'Staff directory, departments, access permissions and property configuration', Icons.admin_panel_settings_outlined, 'hotel_staff_admin'),
    _HotelWorkspace('Property profile', 'Hotel identity, address, tax and operating settings', Icons.domain_outlined, 'hotel_property'),
    _HotelWorkspace('Room management', 'Create, edit and manage room status', Icons.bed_outlined, 'hotel_room'),
    _HotelWorkspace('Room types', 'Room categories, capacity and base rates', Icons.king_bed_outlined, 'hotel_room_type'),
    _HotelWorkspace('Buildings', 'Manage hotel buildings', Icons.apartment_outlined, 'hotel_building'),
    _HotelWorkspace('Floors', 'Manage floors and building layout', Icons.layers_outlined, 'hotel_floor'),
    _HotelWorkspace('Amenities', 'Create hotel amenities and facilities', Icons.wifi_outlined, 'hotel_amenity'),
    _HotelWorkspace('Tariffs', 'Configure room rates, plans, taxes and validity', Icons.price_change_outlined, 'hotel_tariff'),
    _HotelWorkspace('Reservations', 'Bookings, availability and room allocation', Icons.calendar_month_outlined, 'hotel_reservation'),
    _HotelWorkspace('Room allocation', 'Reservation room assignments', Icons.meeting_room_outlined, 'hotel_room_allocation'),
    _HotelWorkspace('Guest management', 'Guest profiles and registration', Icons.people_alt_outlined, 'hotel_guest'),
    _HotelWorkspace('Guest CRM & relationship management', 'Guest timeline, preferences, VIP tags, consent, complaints and CRM reports', Icons.support_agent_outlined, 'hotel_guest_crm'),
    _HotelWorkspace('Guest Portal & Self-Service', 'Public booking settings, room catalogue, guest access and checkout requests', Icons.public_outlined, 'hotel_guest_portal'),
    _HotelWorkspace('Guest identity document vault', 'Private identity uploads, expiry alerts and document verification', Icons.lock_outline, 'hotel_guest_identity_vault'),
    _HotelWorkspace('Guest check-in / check-out', 'Reservation lifecycle and arrivals/departures', Icons.login_outlined, 'hotel_reservation'),
    _HotelWorkspace('Housekeeping', 'Cleaning tasks and room readiness', Icons.cleaning_services_outlined, 'hotel_housekeeping_task'),
    _HotelWorkspace('Maintenance requests', 'Room maintenance requests', Icons.handyman_outlined, 'hotel_maintenance_request'),
    _HotelWorkspace('Maintenance work orders', 'Assigned work, progress and completion', Icons.build_outlined, 'hotel_maintenance_work_order'),
    _HotelWorkspace('Laundry', 'Laundry orders, status and guest folio charges', Icons.local_laundry_service_outlined, 'hotel_ops:0'),
    _HotelWorkspace('Linen & Minibar', 'Linen stock, minibar replenishment and charges', Icons.inventory_2_outlined, 'hotel_ops:1'),
    _HotelWorkspace('Lost & Found', 'Register and track found guest belongings', Icons.find_in_page_outlined, 'hotel_ops:2'),
    _HotelWorkspace('Maintenance', 'Requests, technician assignment and work orders', Icons.handyman_outlined, 'hotel_ops:3'),
    _HotelWorkspace('Digital Check-in', 'Review guest-submitted check-in details', Icons.how_to_reg_outlined, 'hotel_ops:4'),
    _HotelWorkspace('Guest Requests', 'Track and complete guest service requests', Icons.room_service_outlined, 'hotel_ops:5'),
    _HotelWorkspace('Laundry Vendors & Linen Dispatch', 'Vendor directory, dispatch batches, returned and damaged linen reconciliation', Icons.local_laundry_service_outlined, 'hotel_ops:6'),
  ];

  late Future<Map<String, dynamic>?> _hotel;
  late Future<Map<String, int>> _syncStatus;
  String _roomStatusFilter = 'all';
  DateTime _selectedDate = DateTime.now();

  @override
  void initState() {
    super.initState();
    _hotel = _load();
    _syncStatus = _loadSyncStatus();
  }

  Future<Map<String, dynamic>?> _load() async {
    final actor = widget.actor;
    final client = sb.Supabase.instance.client;
    final restaurantId = actor.restaurantId;
    final local = HotelWorkspaceRepository(AppDatabase.instance);
    if (restaurantId == null || restaurantId.trim().isEmpty ||
        !(actor.isOwner || actor.user.role == 'manager')) {
      return null;
    }

    // A local-PIN Android session may legitimately have no Supabase user.
    // Only reject a different authenticated cloud identity; do not reject the
    // local session merely because Supabase auth is currently unavailable.
    final cloudUser = client.auth.currentUser;
    if (cloudUser != null && cloudUser.id != actor.user.id) return null;

    try {
      if (cloudUser == null) throw StateError('Cloud session unavailable');
      final membership = await client.from('restaurant_memberships')
          .select('role').eq('restaurant_id', restaurantId)
          .eq('user_id', actor.user.id).eq('status', 'active').maybeSingle();
      if (!['owner', 'manager'].contains(membership?['role'])) return null;

      // Fetch the property and rooms separately. This avoids an embedded
      // relationship failure hiding the entire dashboard when PostgREST
      // relationship metadata or room-level RLS differs between deployments.
      final properties = await client.from('hotel_properties')
          .select('id, display_name')
          .eq('restaurant_id', restaurantId).limit(1);
      if (properties.isEmpty) return await _loadLocalSnapshot(local, restaurantId);
      final property = Map<String, dynamic>.from(properties.first);
      final hotelId = property['id']?.toString() ?? '';
      if (hotelId.isEmpty) return await _loadLocalSnapshot(local, restaurantId);
      final cloudRooms = await client.from('hotel_rooms')
          .select('id, room_number, operational_status, is_active')
          .eq('hotel_id', hotelId);
      property['hotel_rooms'] = cloudRooms;
      return await _withOperationalCounts(property, local, hotelId);
    } catch (_) {
      return _loadLocalSnapshot(local, restaurantId);
    }
  }

  Future<Map<String, dynamic>?> _loadLocalSnapshot(
    HotelWorkspaceRepository repository,
    String restaurantId,
  ) async {
    final property = await repository.getPropertyForRestaurant(restaurantId);
    if (property == null) return null;
    final hotelId = property['id'];
    if (hotelId is! String || hotelId.isEmpty) return null;
    final rooms = await repository.listForHotel(
      entityType: 'hotel_room', hotelId: hotelId,
    );
    return _withOperationalCounts({
      'id': hotelId,
      'display_name': property['display_name'] ?? property['name'] ?? 'Hotel',
      'hotel_rooms': rooms,
      'offline_snapshot': true,
    }, repository, hotelId);
  }

  Future<Map<String, dynamic>> _withOperationalCounts(
    Map<String, dynamic> hotel,
    HotelWorkspaceRepository repository,
    String hotelId,
  ) async {
    // Dashboard counts are derived from the same tenant-scoped local snapshots
    // used by the native workspaces, so they remain available offline.
    Future<List<Map<String, Object?>>> safeList(String type) async {
      try {
        return await repository.listForHotel(entityType: type, hotelId: hotelId);
      } catch (_) {
        return const [];
      }
    }

    final results = await Future.wait([
      safeList('hotel_reservation'),
      safeList('hotel_guest'),
      safeList('hotel_housekeeping_task'),
      safeList('hotel_maintenance_request'),
      safeList('hotel_guest_folio'),
    ]);
    final reservations = results[0];
    final tasks = results[2];
    final maintenance = results[3];
    final folios = results[4];
    bool activeStatus(Map<String, Object?> row, Set<String> terminal) =>
        !terminal.contains(row['status']?.toString().toLowerCase());

    Object? firstValue(Map<String, Object?> row, List<String> keys) {
      for (final key in keys) {
        if (row[key] != null) return row[key];
      }
      return null;
    }
    final arrivals = reservations.where((row) =>
      HotelDashboardMetrics.matchesDate(firstValue(row, ['check_in_date', 'arrival_date', 'check_in']), _selectedDate) &&
      !{'cancelled', 'no_show', 'checked_out'}.contains(row['status']?.toString().toLowerCase())).length;
    final departures = reservations.where((row) =>
      HotelDashboardMetrics.matchesDate(firstValue(row, ['check_out_date', 'departure_date', 'check_out']), _selectedDate) &&
      !{'cancelled', 'no_show', 'checked_out'}.contains(row['status']?.toString().toLowerCase())).length;

    return {
      ...hotel,
      'operational_counts': {
        'reservations': reservations.where((row) =>
          activeStatus(row, {'cancelled', 'checked_out', 'no_show'})).length,
        'arrivals': arrivals,
        'departures': departures,
        'guests': results[1].length,
        'housekeeping': tasks.where((row) =>
          !{'completed', 'cancelled'}.contains(row['status']?.toString().toLowerCase())).length,
        'maintenance': maintenance.where((row) =>
          !{'completed', 'cancelled', 'closed'}.contains(row['status']?.toString().toLowerCase())).length,
        'open_folios': folios.where((row) =>
          !{'closed', 'settled', 'cancelled'}.contains(row['status']?.toString().toLowerCase())).length,
      },
    };
  }

  Future<Map<String, int>> _loadSyncStatus() async {
    final db = await AppDatabase.instance.database;
    final rows = await db.rawQuery(
      "SELECT status, COUNT(*) AS total FROM sync_queue GROUP BY status",
    );
    final counts = <String, int>{};
    for (final row in rows) {
      counts[row['status']?.toString() ?? 'unknown'] =
          (row['total'] as num?)?.toInt() ?? 0;
    }
    final inbox = await db.rawQuery(
      "SELECT COUNT(*) AS total FROM sync_inbox WHERE status = 'rejected'",
    );
    return {
      'pending': (counts['pending'] ?? 0) + (counts['in_progress'] ?? 0),
      'failed': counts['failed'] ?? 0,
      'rejected': (inbox.first['total'] as num?)?.toInt() ?? 0,
    };
  }

  Future<void> _openWorkspace(
    Map<String, dynamic> hotel, String title, String entityType,
  ) async {
    final restaurantId = widget.actor.restaurantId;
    if (restaurantId == null) return;
    await Navigator.of(context).push(MaterialPageRoute<void>(
      builder: (_) => HotelNativeWorkspacePage(
        title: title,
        hotelId: hotel['id'] as String,
        restaurantId: restaurantId,
        entityType: entityType,
      ),
    ));
    if (mounted) await _refresh();
  }

  Future<void> _refresh() async {
    setState(() {
      _hotel = _load();
      _syncStatus = _loadSyncStatus();
    });
    try {
      await _hotel;
    } catch (_) {
      // FutureBuilder renders the retry state.
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Hotel Dashboard'), actions: [
      if (widget.onSwitch != null)
        IconButton(onPressed: widget.onSwitch, tooltip: 'Switch restaurant', icon: const Icon(Icons.swap_horiz)),
      if (widget.onSignOut != null)
        IconButton(onPressed: widget.onSignOut, tooltip: 'Sign out all devices', icon: const Icon(Icons.logout)),
      IconButton(onPressed: _refresh, tooltip: 'Refresh', icon: const Icon(Icons.refresh)),
    ]),
    body: FutureBuilder<Map<String, dynamic>?>(
      future: _hotel,
      builder: (context, snapshot) {
        if (snapshot.connectionState != ConnectionState.done) {
          return const Center(child: CircularProgressIndicator());
        }
        final hotel = snapshot.data;
        if (hotel == null) {
          return Center(child: Padding(padding: const EdgeInsets.all(24), child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(snapshot.hasError ? 'Unable to load hotel data. Check your connection.'
                  : 'No accessible hotel for this restaurant. Select a hotel workspace with owner or manager access.'),
              TextButton(onPressed: _refresh, child: const Text('Retry')),
            ],
          )));
        }
        final rooms = (hotel['hotel_rooms'] as List).where((r) => r['is_active'] == true).toList();
        return RefreshIndicator(onRefresh: _refresh, child: ListView(
          physics: const AlwaysScrollableScrollPhysics(),
          padding: const EdgeInsets.all(16),
          children: [
            Row(children: [
              Expanded(child: Text(
                (hotel['display_name'] ?? hotel['name'] ?? 'Hotel').toString(),
                style: Theme.of(context).textTheme.headlineSmall,
              )),
              TextButton.icon(
                onPressed: () async {
                  final picked = await showDatePicker(
                    context: context,
                    initialDate: _selectedDate,
                    firstDate: DateTime(2020),
                    lastDate: DateTime(2100),
                  );
                  if (picked != null && mounted) {
                    setState(() => _selectedDate = picked);
                    await _refresh();
                  }
                },
                icon: const Icon(Icons.calendar_today_outlined, size: 18),
                label: Text('${_selectedDate.day.toString().padLeft(2, '0')}/${_selectedDate.month.toString().padLeft(2, '0')}/${_selectedDate.year}'),
              ),
            ]),
            const SizedBox(height: 12),
            Text('${rooms.length} active rooms'),
            if (hotel['offline_snapshot'] == true)
              const Padding(
                padding: EdgeInsets.only(top: 6),
                child: Text('Offline snapshot · counts reflect the latest locally synchronized data'),
              ),
            const SizedBox(height: 8),
            FutureBuilder<Map<String, int>>(
              future: _syncStatus,
              builder: (context, sync) {
                if (sync.connectionState != ConnectionState.done || !sync.hasData) {
                  return const Chip(avatar: Icon(Icons.sync, size: 16), label: Text('Sync status loading'));
                }
                final pending = sync.data!['pending'] ?? 0;
                final failed = sync.data!['failed'] ?? 0;
                final rejected = sync.data!['rejected'] ?? 0;
                final hasIssues = failed > 0 || rejected > 0;
                return Wrap(spacing: 8, children: [
                  Chip(
                    avatar: Icon(hotel['offline_snapshot'] == true ? Icons.cloud_off_outlined : Icons.cloud_done_outlined, size: 16),
                    label: Text(hotel['offline_snapshot'] == true ? 'Offline · local snapshot' : 'Cloud connected'),
                  ),
                  Chip(
                    avatar: Icon(hasIssues ? Icons.warning_amber_rounded : Icons.sync, size: 16),
                    label: Text('$pending pending · $failed failed · $rejected rejected'),
                  ),
                ]);
              },
            ),
            const SizedBox(height: 12),
            _HotelOperationsSummary(
              counts: Map<String, dynamic>.from(
                hotel['operational_counts'] as Map? ?? const {},
              ),
            ),
            const SizedBox(height: 12),
            _HotelQuickActions(
              onReservations: () => _openWorkspace(hotel, 'Reservations', 'hotel_reservation'),
              onCheckIn: () => _openWorkspace(hotel, 'Guest check-in / check-out', 'hotel_reservation'),
              onAllocation: () => _openWorkspace(hotel, 'Room allocation', 'hotel_room_allocation'),
              onHousekeeping: () async {
                await Navigator.of(context).push(MaterialPageRoute<void>(
                  builder: (_) => HotelHousekeepingPage(hotelId: hotel['id'] as String),
                ));
                if (mounted) await _refresh();
              },
            ),
            const SizedBox(height: 12),
            Wrap(spacing: 8, children: [
              for (final status in ['all','available','occupied','reserved','cleaning','maintenance','blocked'])
                FilterChip(
                  selected: _roomStatusFilter == status,
                  label: Text(status == 'all'
                    ? 'All rooms · ${rooms.length}'
                    : '$status · ${rooms.where((r) => HotelDashboardMetrics.roomStatus(r['operational_status']) == status).length}'),
                  onSelected: (_) => setState(() => _roomStatusFilter = status),
                ),
            ]),
            Card(child: ListTile(
              leading: const Icon(Icons.cleaning_services_outlined),
              title: const Text('Housekeeping & Room Readiness'),
              subtitle: const Text('Staff tasks, cleaning workflow, inspections, supplies and room readiness'),
              trailing: const Icon(Icons.chevron_right),
              onTap: () async {
                await Navigator.of(context).push(MaterialPageRoute<void>(
                  builder: (_) => HotelHousekeepingPage(hotelId: hotel['id'] as String),
                ));
                if (mounted) await _refresh();
              },
            )),
            Card(child: ListTile(
              leading: const Icon(Icons.receipt_long_outlined),
              title: const Text('Guest Folios & Finance'),
              subtitle: const Text('Balances, charges, payments, invoices, refunds and checkout'),
              trailing: const Icon(Icons.chevron_right),
              onTap: () async {
                await Navigator.of(context).push(MaterialPageRoute<void>(
                  builder: (_) => HotelFinancePage(restaurantId: widget.actor.restaurantId!),
                ));
                if (mounted) await _refresh();
              },
            )),
            Card(child: ListTile(
              leading: const Icon(Icons.account_balance_wallet_outlined),
              title: const Text('Cash Drawer & Reconciliation'),
              subtitle: const Text('Opening float, cash in/out, closing count and variance reconciliation'),
              trailing: const Icon(Icons.chevron_right),
              onTap: () async {
                await Navigator.of(context).push(MaterialPageRoute<void>(
                  builder: (_) => HotelCashDrawerPage(restaurantId: widget.actor.restaurantId!),
                ));
                if (mounted) await _refresh();
              },
            )),
            Card(child: ListTile(
              leading: const Icon(Icons.room_service_outlined),
              title: const Text('Room Service POS'),
              subtitle: const Text('Create guest orders, send kitchen tickets and charge the guest folio'),
              trailing: const Icon(Icons.chevron_right),
              onTap: () async {
                await Navigator.of(context).push(MaterialPageRoute<void>(
                  builder: (_) => HotelRoomServicePage(
                    hotelId: hotel['id'] as String,
                    restaurantId: widget.actor.restaurantId!,
                  ),
                ));
                if (mounted) await _refresh();
              },
            )),
            Card(child: ListTile(
              leading: const Icon(Icons.apartment_outlined),
              title: const Text('Hotel Operations'),
              subtitle: const Text('Laundry, linen, minibar, lost & found, maintenance and digital check-in'),
              trailing: const Icon(Icons.chevron_right),
              onTap: () async {
                await Navigator.of(context).push(MaterialPageRoute<void>(
                  builder: (_) => HotelOperationsPage(hotelId: hotel['id'] as String),
                ));
                if (mounted) await _refresh();
              },
            )),
            Card(child: ListTile(
              leading: const Icon(Icons.sync_alt_outlined),
              title: const Text('Channel Manager, Reports & Sync'),
              subtitle: const Text('OTA channels, inventory reconciliation, revenue intelligence and recovery controls'),
              trailing: const Icon(Icons.chevron_right),
              onTap: () async {
                await Navigator.of(context).push(MaterialPageRoute<void>(
                  builder: (_) => HotelChannelManagerPage(
                    hotelId: hotel['id'] as String,
                    restaurantId: widget.actor.restaurantId!,
                  ),
                ));
                if (mounted) await _refresh();
              },
            )),
            Card(child: ListTile(
              leading: const Icon(Icons.analytics_outlined),
              title: const Text('Hotel Reports, Inventory & Lifecycle'),
              subtitle: const Text('Reservation reports, stock alerts, purchases, lifecycle events and notifications'),
              trailing: const Icon(Icons.chevron_right),
              onTap: () async {
                await Navigator.of(context).push(MaterialPageRoute<void>(
                  builder: (_) => HotelReportsInventoryPage(hotelId: hotel['id'] as String),
                ));
                if (mounted) await _refresh();
              },
            )),
            const Divider(),
            for (final item in _workspaces)
              ListTile(
                leading: Icon(item.icon), title: Text(item.title), subtitle: Text(item.subtitle),
                trailing: const Icon(Icons.chevron_right),
                onTap: () async {
                  final operationsTab = item.entityType.startsWith('hotel_ops:')
                      ? int.tryParse(item.entityType.split(':').last)
                      : null;
                  await Navigator.of(context).push(MaterialPageRoute<void>(
                    builder: (_) => item.entityType == 'hotel_staff_admin'
                        ? HotelStaffAdminPage(hotelId: hotel['id'] as String, restaurantId: widget.actor.restaurantId!)
                        : item.entityType == 'hotel_ops:6'
                        ? HotelLaundryVendorsPage(hotelId: hotel['id'] as String)
                        : item.entityType == 'hotel_guest_portal'
                        ? HotelGuestPortalPage(hotelId: hotel['id'] as String)
                        : item.entityType == 'hotel_guest_crm'
                        ? HotelGuestCrmPage(hotelId: hotel['id'] as String)
                        : item.entityType == 'hotel_guest_identity_vault'
                        ? HotelGuestIdentityVaultPage(hotelId: hotel['id'] as String)
                        : operationsTab == null
                        ? HotelNativeWorkspacePage(
                            title: item.title,
                            hotelId: hotel['id'] as String,
                            restaurantId: widget.actor.restaurantId!,
                            entityType: item.entityType,
                          )
                        : HotelOperationsPage(
                            hotelId: hotel['id'] as String,
                            initialTabIndex: operationsTab,
                          ),
                  ));
                  if (mounted) await _refresh();
                },
              ),
            const Divider(),
            const SizedBox(height: 12),
            Text('Rooms', style: Theme.of(context).textTheme.titleLarge),
            const SizedBox(height: 4),
            Text(_roomStatusFilter == 'all' ? 'Select a room to view its details and actions.' : 'Showing rooms with status: $_roomStatusFilter', style: Theme.of(context).textTheme.bodySmall),
            const SizedBox(height: 8),
            if (rooms.isEmpty)
              const Card(child: Padding(
                padding: EdgeInsets.all(20),
                child: Text('No rooms have been added yet. Open Room management to create the first room.'),
              ))
            else if (rooms.where((r) => _roomStatusFilter == 'all' || HotelDashboardMetrics.roomStatus(r['operational_status']) == _roomStatusFilter).isEmpty)
              const Card(child: Padding(padding: EdgeInsets.all(18), child: Text('No rooms match this status. Choose another status to see rooms.')))
            else
              GridView.builder(
                shrinkWrap: true,
                physics: const NeverScrollableScrollPhysics(),
                gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
                  maxCrossAxisExtent: 220,
                  mainAxisExtent: 112,
                  crossAxisSpacing: 10,
                  mainAxisSpacing: 10,
                ),
                itemCount: rooms.where((r) => _roomStatusFilter == 'all' || (r['operational_status']?.toString().toLowerCase() ?? 'unknown') == _roomStatusFilter).length,
                itemBuilder: (context, index) {
                  final visibleRooms = rooms.where((r) => _roomStatusFilter == 'all' || (r['operational_status']?.toString().toLowerCase() ?? 'unknown') == _roomStatusFilter).toList();
                  final room = Map<String, dynamic>.from(visibleRooms[index] as Map);
                  final roomNumber = room['room_number']?.toString() ?? '—';
                  final status = room['operational_status']?.toString() ?? 'unknown';
                  return Card(
                    clipBehavior: Clip.antiAlias,
                    child: InkWell(
                      onTap: () async {
                        await Navigator.of(context).push(MaterialPageRoute<void>(
                          builder: (_) => HotelNativeWorkspacePage(
                            title: 'Room management',
                            hotelId: hotel['id'] as String,
                            restaurantId: widget.actor.restaurantId!,
                            entityType: 'hotel_room',
                            initialRecordId: room['id']?.toString(),
                          ),
                        ));
                        if (mounted) await _refresh();
                      },
                      child: Padding(
                        padding: const EdgeInsets.all(12),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          mainAxisAlignment: MainAxisAlignment.spaceBetween,
                          children: [
                            const Row(children: [
                              Icon(Icons.bed_outlined),
                              Spacer(),
                              Icon(Icons.chevron_right),
                            ]),
                            Text('Room $roomNumber', style: Theme.of(context).textTheme.titleMedium),
                            Text(status, style: Theme.of(context).textTheme.bodySmall),
                          ],
                        ),
                      ),
                    ),
                  );
                },
              ),
          ],
        ));
      },
    ),
  );
}


class _HotelQuickActions extends StatelessWidget {
  const _HotelQuickActions({
    required this.onReservations,
    required this.onCheckIn,
    required this.onAllocation,
    required this.onHousekeeping,
  });

  final VoidCallback onReservations;
  final VoidCallback onCheckIn;
  final VoidCallback onAllocation;
  final VoidCallback onHousekeeping;

  @override
  Widget build(BuildContext context) {
    final actions = <(String, IconData, VoidCallback)>[
      ('Reservations', Icons.calendar_month_outlined, onReservations),
      ('Check-in / out', Icons.login_outlined, onCheckIn),
      ('Room allocation', Icons.meeting_room_outlined, onAllocation),
      ('Housekeeping', Icons.cleaning_services_outlined, onHousekeeping),
    ];
    return LayoutBuilder(builder: (context, constraints) {
      final columns = constraints.maxWidth >= 760 ? 4 : 2;
      return GridView.count(
        crossAxisCount: columns,
        shrinkWrap: true,
        physics: const NeverScrollableScrollPhysics(),
        crossAxisSpacing: 8,
        mainAxisSpacing: 8,
        childAspectRatio: constraints.maxWidth < 380 ? 2.25 : 2.8,
        children: [
          for (final action in actions)
            Card(
              clipBehavior: Clip.antiAlias,
              child: InkWell(
                onTap: action.$3,
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                  child: Row(children: [
                    Icon(action.$2, color: Theme.of(context).colorScheme.primary),
                    const SizedBox(width: 8),
                    Expanded(child: Text(action.$1,
                      style: Theme.of(context).textTheme.labelLarge,
                      maxLines: 2, overflow: TextOverflow.ellipsis)),
                    const Icon(Icons.chevron_right, size: 18),
                  ]),
                ),
              ),
            ),
        ],
      );
    });
  }
}

class _HotelOperationsSummary extends StatelessWidget {
  const _HotelOperationsSummary({required this.counts});

  final Map<String, dynamic> counts;

  @override
  Widget build(BuildContext context) {
    const items = <(String, String, IconData)>[
      ('Reservations', 'reservations', Icons.calendar_month_outlined),
      ('Arrivals', 'arrivals', Icons.login_outlined),
      ('Departures', 'departures', Icons.logout_outlined),
      ('Guests', 'guests', Icons.people_alt_outlined),
      ('Housekeeping', 'housekeeping', Icons.cleaning_services_outlined),
      ('Maintenance', 'maintenance', Icons.handyman_outlined),
      ('Open folios', 'open_folios', Icons.receipt_long_outlined),
    ];
    return LayoutBuilder(builder: (context, constraints) {
      final columns = constraints.maxWidth >= 760 ? 4 : 2;
      return GridView.count(
        crossAxisCount: columns,
        shrinkWrap: true,
        physics: const NeverScrollableScrollPhysics(),
        crossAxisSpacing: 8,
        mainAxisSpacing: 8,
        childAspectRatio: 2.6,
        children: [
          for (final item in items)
            Card(
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                child: Row(children: [
                  Icon(item.$3, size: 22),
                  const SizedBox(width: 10),
                  Expanded(child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      Text('${counts[item.$2] ?? 0}',
                        style: Theme.of(context).textTheme.titleLarge),
                      Text(item.$1, maxLines: 1, overflow: TextOverflow.ellipsis,
                        style: Theme.of(context).textTheme.bodySmall),
                    ],
                  )),
                ]),
              ),
            ),
        ],
      );
    });
  }
}

class _HotelWorkspace {
  const _HotelWorkspace(this.title, this.subtitle, this.icon, this.entityType);
  final String title;
  final String subtitle;
  final IconData icon;
  final String entityType;
}
