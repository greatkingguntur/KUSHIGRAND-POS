import 'dart:async';
import 'dart:convert';

// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart' as sb;
import 'package:webview_flutter/webview_flutter.dart';

import '../data/auth_repository.dart';
import '../data/app_database.dart';
import '../data/hotel_workspace_repository.dart';
import '../services/cloud_config.dart';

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
    _HotelWorkspace('Reservations', 'Bookings, availability and room allocation', Icons.calendar_month_outlined, 'hotel-reservations.html'),
    _HotelWorkspace('Guest management', 'Guest profiles, registration and history', Icons.people_alt_outlined, 'hotel-customer-data.html'),
    _HotelWorkspace('Guest check-in', 'Arrival review, check-in and check-out', Icons.login_outlined, 'hotel-guest-checkin-review.html'),
    _HotelWorkspace('Guest folios', 'Charges, payments, invoices and settlement', Icons.receipt_long_outlined, 'hotel-guest-folio-management.html'),
    _HotelWorkspace('Housekeeping', 'Room status, cleaning and inspections', Icons.cleaning_services_outlined, 'hotel-housekeeping.html'),
    _HotelWorkspace('Maintenance', 'Maintenance requests and room readiness', Icons.handyman_outlined, 'hotel-maintenance.html'),
    _HotelWorkspace('Laundry and linen', 'Laundry processing and linen replenishment', Icons.local_laundry_service_outlined, 'hotel-laundry.html'),
    _HotelWorkspace('Room service', 'Guest requests and kitchen fulfilment', Icons.room_service_outlined, 'hotel-food-ordering.html'),
    _HotelWorkspace('Channel manager', 'Rates, inventory, OTA sync and reconciliation', Icons.sync_alt_outlined, 'hotel-lifecycle-control.html'),
    _HotelWorkspace('Guest portal settings', 'Branding, booking and digital check-in', Icons.public_outlined, 'hotel-guest-portal-settings.html'),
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
      return await client.from('hotel_properties')
          .select('id, display_name, hotel_rooms(room_number, operational_status, is_active)')
          .eq('restaurant_id', id).maybeSingle();
    } catch (_) {
      // The native dashboard can still open the last cloud-confirmed snapshot
      // while offline. Workspace mutations are queued by the hotel repository.
      final local = HotelWorkspaceRepository(AppDatabase.instance);
      final property = await local.getPropertyForRestaurant(id);
      if (property == null) return null;
      final hotelId = property['id'];
      if (hotelId is! String || hotelId.isEmpty) return null;
      final rooms = await local.listForHotel(entityType: 'hotel_room', hotelId: hotelId);
      return {
        'id': hotelId,
        'display_name': property['display_name'] ?? property['name'] ?? 'Hotel',
        'hotel_rooms': rooms,
        'offline_snapshot': true,
      };
    }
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
    appBar: AppBar(title: const Text('Hotel POS'), actions: [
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
            Wrap(spacing: 8, children: [
              for (final status in ['available','occupied','reserved','cleaning','maintenance','blocked'])
                Chip(label: Text('$status · ${rooms.where((r) => r['operational_status'] == status).length}')),
            ]),
            const Divider(),
            for (final item in _workspaces)
              ListTile(
                leading: Icon(item.icon), title: Text(item.title), subtitle: Text(item.subtitle),
                trailing: const Icon(Icons.chevron_right),
                onTap: () async {
                  await Navigator.of(context).push(MaterialPageRoute<void>(
                    builder: (_) => _HotelDetail(item, widget.actor, hotel['id'] as String),
                  ));
                  if (mounted) await _refresh();
                },
              ),
            const Divider(),
            for (final room in rooms)
              ListTile(leading: const Icon(Icons.bed_outlined),
                title: Text("Room ${room['room_number']}"),
                trailing: Text(room['operational_status'] as String)),
          ],
        ));
      },
    ),
  );
}

class _HotelDetail extends StatefulWidget {
  const _HotelDetail(this.item, this.actor, this.hotelId);
  final _HotelWorkspace item;
  final AuthSession actor;
  final String hotelId;

  @override
  State<_HotelDetail> createState() => _HotelDetailState();
}

class _HotelDetailState extends State<_HotelDetail> {
  late final WebViewController _controller;
  late final StreamSubscription<sb.AuthState> _events;
  late final Uri _url;
  bool _failed = false;
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _url = Uri.https('funtastikpos.co.in', '/${widget.item.path}',
        {'androidHotel': '1', 'hotel_id': widget.hotelId});
    _controller = WebViewController()
      ..setJavaScriptMode(JavaScriptMode.unrestricted)
      ..setNavigationDelegate(NavigationDelegate(
        onNavigationRequest: (request) => request.url == _url.toString()
            ? NavigationDecision.navigate : NavigationDecision.prevent,
        onPageFinished: (url) async {
          if (mounted && url == _url.toString()) await _bind();
        },
        onWebResourceError: (error) {
          if (mounted && error.isForMainFrame == true) _fail();
        },
      ))
      ..loadRequest(_url);
    _events = sb.Supabase.instance.client.auth.onAuthStateChange.listen((event) {
      if (!mounted) return;
      if (event.session?.user.id != widget.actor.user.id) {
        _fail();
      } else if (!_loading && !_failed) {
        _bind();
      }
    }, onError: (Object _) => _fail());
  }

  void _fail() {
    if (mounted) setState(() { _failed = true; _loading = false; });
  }

  Future<void> _bind() async {
    try {
      final expected = _url.toString();
      if (!mounted || await _controller.currentUrl() != expected || !mounted) return;
      final session = sb.Supabase.instance.client.auth.currentSession;
      if (session == null || session.isExpired || session.user.emailConfirmedAt == null || session.user.id != widget.actor.user.id ||
          cloudUrl != 'https://fviuwzfjaajlcpmucoct.supabase.co') {
        _fail();
        return;
      }
      // Never serialize the native refresh token or write credentials to web storage.
      final payload = jsonEncode({
        'token': session.accessToken,
        'user': {'id': session.user.id, 'email': session.user.email, 'email_confirmed_at': session.user.emailConfirmedAt},
        'restaurant': widget.actor.restaurantId,
        'hotel': widget.hotelId,
      });
      final ok = await _controller.runJavaScriptReturningResult(
        'window.top === window && location.href === ${jsonEncode(expected)} && '
        'typeof window.bindHotelSession === "function" && window.bindHotelSession($payload)',
      );
      if (mounted) setState(() { _loading = false; _failed = ok.toString() != 'true'; });
    } catch (_) {
      _fail();
    }
  }

  @override
  void dispose() {
    _events.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: Text(widget.item.title)),
    body: _failed ? Center(child: TextButton(
      onPressed: () {
        setState(() { _failed = false; _loading = true; });
        _controller.loadRequest(_url);
      },
      child: const Text('Unable to connect to Hotel POS. Retry'),
    )) : Stack(children: [
      WebViewWidget(controller: _controller),
      if (_loading) const LinearProgressIndicator(),
    ]),
  );
}

class _HotelWorkspace {
  const _HotelWorkspace(this.title, this.subtitle, this.icon, this.path);
  final String title;
  final String subtitle;
  final IconData icon;
  final String path;
}
