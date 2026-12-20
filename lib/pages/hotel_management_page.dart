// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:webview_flutter/webview_flutter.dart';

/// Hotel operations bridge for the Android app.
///
/// The hotel workspaces are already implemented on Funtastik Web POS and use
/// the same Supabase tenant APIs. This screen keeps those workflows available
/// on Android while native equivalents are delivered incrementally.
class HotelManagementPage extends StatefulWidget {
  const HotelManagementPage({super.key});

  @override
  State<HotelManagementPage> createState() => _HotelManagementPageState();
}

class _HotelManagementPageState extends State<HotelManagementPage> {
  static const _base = 'https://funtastikpos.co.in/';
  static const _workspaces = <_HotelWorkspace>[
    _HotelWorkspace('Hotel dashboard', 'Rooms, occupancy and daily operations', Icons.dashboard_outlined, 'hotel-dashboard.html'),
    _HotelWorkspace('Reservations', 'Bookings, availability and room allocation', Icons.calendar_month_outlined, 'hotel-reservations.html'),
    _HotelWorkspace('Guest management', 'Guest profiles, registration and history', Icons.people_alt_outlined, 'hotel-customer-data.html'),
    _HotelWorkspace('Guest check-in', 'Arrival review, check-in and check-out', Icons.login_outlined, 'hotel-guest-checkin.html'),
    _HotelWorkspace('Guest folios', 'Charges, payments, invoices and settlement', Icons.receipt_long_outlined, 'hotel-guest-folio.html'),
    _HotelWorkspace('Housekeeping', 'Room status, cleaning and inspections', Icons.cleaning_services_outlined, 'hotel-housekeeping.html'),
    _HotelWorkspace('Maintenance', 'Maintenance requests and room readiness', Icons.handyman_outlined, 'hotel-maintenance.html'),
    _HotelWorkspace('Laundry and linen', 'Laundry processing and linen replenishment', Icons.local_laundry_service_outlined, 'hotel-laundry.html'),
    _HotelWorkspace('Room service', 'Guest requests and kitchen fulfilment', Icons.room_service_outlined, 'hotel-food-ordering.html'),
    _HotelWorkspace('Channel manager', 'Rates, inventory, OTA sync and reconciliation', Icons.sync_alt_outlined, 'hotel-lifecycle-control.html'),
    _HotelWorkspace('Guest portal settings', 'Branding, booking and digital check-in', Icons.public_outlined, 'hotel-guest-portal-settings.html'),
  ];

  late final WebViewController _controller;
  String _title = 'Hotel dashboard';
  String? _error;
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _controller = WebViewController()
      ..setJavaScriptMode(JavaScriptMode.unrestricted)
      ..setNavigationDelegate(NavigationDelegate(
        onPageStarted: (_) => setState(() { _loading = true; _error = null; }),
        onPageFinished: (_) => setState(() => _loading = false),
        onWebResourceError: (error) {
          if (error.isForMainFrame == true) {
            setState(() { _loading = false; _error = error.description; });
          }
        },
      ))
      ..loadRequest(Uri.parse('${_base}hotel-dashboard.html'));
  }

  Future<void> _open(_HotelWorkspace workspace) async {
    setState(() { _title = workspace.title; _error = null; });
    await _controller.loadRequest(Uri.parse('$_base${workspace.path}'));
    if (mounted) Navigator.of(context).maybePop();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: Text(_title),
        actions: [
          IconButton(tooltip: 'Refresh', onPressed: () => _controller.reload(), icon: const Icon(Icons.refresh)),
        ],
      ),
      drawer: Drawer(
        child: SafeArea(
          child: ListView(
            children: [
              const ListTile(
                leading: Icon(Icons.hotel_class_outlined, color: Color(0xFF684C9B)),
                title: Text('Funtastik Hotel', style: TextStyle(fontWeight: FontWeight.w800)),
                subtitle: Text('Hotel operations workspace'),
              ),
              const Divider(),
              for (final workspace in _workspaces)
                ListTile(
                  leading: Icon(workspace.icon, color: const Color(0xFF684C9B)),
                  title: Text(workspace.title),
                  subtitle: Text(workspace.subtitle),
                  onTap: () => _open(workspace),
                ),
            ],
          ),
        ),
      ),
      body: Stack(
        children: [
          WebViewWidget(controller: _controller),
          if (_loading) const LinearProgressIndicator(minHeight: 2),
          if (_error != null)
            Center(
              child: Padding(
                padding: const EdgeInsets.all(24),
                child: Column(mainAxisSize: MainAxisSize.min, children: [
                  const Icon(Icons.cloud_off_outlined, size: 42),
                  const SizedBox(height: 12),
                  const Text('Hotel workspace could not be loaded', style: TextStyle(fontWeight: FontWeight.w700)),
                  const SizedBox(height: 8),
                  Text(_error!, textAlign: TextAlign.center),
                  const SizedBox(height: 16),
                  FilledButton.icon(onPressed: () => _controller.reload(), icon: const Icon(Icons.refresh), label: const Text('Try again')),
                ]),
              ),
            ),
        ],
      ),
    );
  }
}

class _HotelWorkspace {
  const _HotelWorkspace(this.title, this.subtitle, this.icon, this.path);
  final String title;
  final String subtitle;
  final IconData icon;
  final String path;
}
