// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart' as sb;

import '../data/auth_repository.dart';
import '../data/app_database.dart';
import '../data/hotel_workspace_repository.dart';
import 'hotel_native_workspace_page.dart';
import 'hotel_room_service_page.dart';
import 'hotel_finance_page.dart';
import 'hotel_housekeeping_page.dart';
import 'hotel_operations_page.dart';
import 'hotel_channel_manager_page.dart';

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
    _HotelWorkspace('Room management', 'Create, edit and manage room status', Icons.bed_outlined, 'hotel_room'),
    _HotelWorkspace('Room types', 'Room categories, capacity and base rates', Icons.king_bed_outlined, 'hotel_room_type'),
    _HotelWorkspace('Buildings', 'Manage hotel buildings', Icons.apartment_outlined, 'hotel_building'),
    _HotelWorkspace('Floors', 'Manage floors and building layout', Icons.layers_outlined, 'hotel_floor'),
    _HotelWorkspace('Reservations', 'Bookings, availability and room allocation', Icons.calendar_month_outlined, 'hotel_reservation'),
    _HotelWorkspace('Room allocation', 'Reservation room assignments', Icons.meeting_room_outlined, 'hotel_room_allocation'),
    _HotelWorkspace('Guest management', 'Guest profiles and registration', Icons.people_alt_outlined, 'hotel_guest'),
    _HotelWorkspace('Guest check-in / check-out', 'Reservation lifecycle and arrivals/departures', Icons.login_outlined, 'hotel_reservation'),
    _HotelWorkspace('Guest folios', 'Charges, balances and settlement records', Icons.receipt_long_outlined, 'hotel_guest_folio'),
    _HotelWorkspace('Folio charges', 'Guest folio charge records', Icons.request_quote_outlined, 'hotel_folio_charge'),
    _HotelWorkspace('Folio payments', 'Guest folio payment records', Icons.payments_outlined, 'hotel_folio_payment'),
    _HotelWorkspace('Housekeeping', 'Cleaning tasks and room readiness', Icons.cleaning_services_outlined, 'hotel_housekeeping_task'),
    _HotelWorkspace('Maintenance requests', 'Room maintenance requests', Icons.handyman_outlined, 'hotel_maintenance_request'),
    _HotelWorkspace('Maintenance work orders', 'Assigned work, progress and completion', Icons.build_outlined, 'hotel_maintenance_work_order'),
    _HotelWorkspace('Laundry', 'Laundry orders, status and guest folio charges', Icons.local_laundry_service_outlined, 'hotel_ops:0'),
    _HotelWorkspace('Linen & Minibar', 'Linen stock, minibar replenishment and charges', Icons.inventory_2_outlined, 'hotel_ops:1'),
    _HotelWorkspace('Lost & Found', 'Register and track found guest belongings', Icons.find_in_page_outlined, 'hotel_ops:2'),
    _HotelWorkspace('Maintenance', 'Requests, technician assignment and work orders', Icons.handyman_outlined, 'hotel_ops:3'),
    _HotelWorkspace('Digital Check-in', 'Review guest-submitted check-in details', Icons.how_to_reg_outlined, 'hotel_ops:4'),
    _HotelWorkspace('Guest Requests', 'Track and complete guest service requests', Icons.room_service_outlined, 'hotel_ops:5'),
  ];

  late Future<Map<String, dynamic>?> _hotel;

  @override
  void initState() {
    super.initState();
    _hotel = _load();
  }

  Future<Map<String, dynamic>?> _load() async {
    final actor = widget.actor;
    final client = sb.Supabase.instance.client;
    final id = actor.restaurantId;
    if (id == null || client.auth.currentUser?.id != actor.user.id ||
        !(actor.isOwner || actor.user.role == 'manager')) {
      return null;
    }
    try {
      final membership = await client.from('restaurant_memberships')
          .select('role').eq('restaurant_id', id).eq('user_id', actor.user.id)
          .eq('status', 'active').maybeSingle();
      if (!['owner', 'manager'].contains(membership?['role'])) return null;
      final property = await client.from('hotel_properties')
          .select('id, display_name, hotel_rooms(id, room_number, operational_status, is_active)')
          .eq('restaurant_id', id).maybeSingle();
      if (property == null) return null;
      return await _withOperationalCounts(
        Map<String, dynamic>.from(property),
        HotelWorkspaceRepository(AppDatabase.instance),
        property['id'] as String,
      );
    } catch (_) {
      // The native dashboard can still open the last cloud-confirmed snapshot
      // while offline. Workspace mutations are queued by the hotel repository.
      final local = HotelWorkspaceRepository(AppDatabase.instance);
      final property = await local.getPropertyForRestaurant(id);
      if (property == null) return null;
      final hotelId = property['id'];
      if (hotelId is! String || hotelId.isEmpty) return null;
      final rooms = await local.listForHotel(entityType: 'hotel_room', hotelId: hotelId);
      return _withOperationalCounts({
        'id': hotelId,
        'display_name': property['display_name'] ?? property['name'] ?? 'Hotel',
        'hotel_rooms': rooms,
        'offline_snapshot': true,
      }, local, hotelId);
    }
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

    return {
      ...hotel,
      'operational_counts': {
        'reservations': reservations.where((row) =>
          activeStatus(row, {'cancelled', 'checked_out', 'no_show'})).length,
        'arrivals': reservations.where((row) =>
          row['status']?.toString() == 'confirmed').length,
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

  Future<void> _refresh() async {
    setState(() => _hotel = _load());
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
            Text(hotel['display_name'] as String, style: Theme.of(context).textTheme.headlineSmall),
            const SizedBox(height: 12),
            Text('${rooms.length} active rooms'),
            if (hotel['offline_snapshot'] == true)
              const Padding(
                padding: EdgeInsets.only(top: 6),
                child: Text('Offline snapshot · counts reflect the latest locally synchronized data'),
              ),
            const SizedBox(height: 12),
            _HotelOperationsSummary(
              counts: Map<String, dynamic>.from(
                hotel['operational_counts'] as Map? ?? const {},
              ),
            ),
            const SizedBox(height: 12),
            Wrap(spacing: 8, children: [
              for (final status in ['available','occupied','reserved','cleaning','maintenance','blocked'])
                Chip(label: Text('$status · ${rooms.where((r) => r['operational_status'] == status).length}')),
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
                    builder: (_) => operationsTab == null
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
            const SizedBox(height: 8),
            if (rooms.isEmpty)
              const Card(child: Padding(
                padding: EdgeInsets.all(20),
                child: Text('No rooms have been added yet. Open Room management to create the first room.'),
              ))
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
                itemCount: rooms.length,
                itemBuilder: (context, index) {
                  final room = Map<String, dynamic>.from(rooms[index] as Map);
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


class _HotelOperationsSummary extends StatelessWidget {
  const _HotelOperationsSummary({required this.counts});

  final Map<String, dynamic> counts;

  @override
  Widget build(BuildContext context) {
    const items = <(String, String, IconData)>[
      ('Reservations', 'reservations', Icons.calendar_month_outlined),
      ('Arrivals', 'arrivals', Icons.login_outlined),
      ('Guests', 'guests', Icons.people_alt_outlined),
      ('Housekeeping', 'housekeeping', Icons.cleaning_services_outlined),
      ('Maintenance', 'maintenance', Icons.handyman_outlined),
      ('Open folios', 'open_folios', Icons.receipt_long_outlined),
    ];
    return LayoutBuilder(builder: (context, constraints) {
      final columns = constraints.maxWidth >= 760 ? 3 : 2;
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
