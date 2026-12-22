// ignore_for_file: use_build_context_synchronously, deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

/// Native Flutter management for the public hotel guest portal and guest self-service.
class HotelGuestPortalPage extends StatefulWidget {
  const HotelGuestPortalPage({super.key, required this.hotelId});
  final String hotelId;

  @override
  State<HotelGuestPortalPage> createState() => _HotelGuestPortalPageState();
}

class _HotelGuestPortalPageState extends State<HotelGuestPortalPage>
    with SingleTickerProviderStateMixin {
  final _db = Supabase.instance.client;
  late final TabController _tabs;
  bool _loading = true;
  bool _saving = false;
  String? _error;
  Map<String, dynamic>? _property;
  List<Map<String, dynamic>> _roomTypes = [];
  List<Map<String, dynamic>> _reservations = [];
  List<Map<String, dynamic>> _checkoutRequests = [];
  List<Map<String, dynamic>> _guests = [];
  final _slug = TextEditingController();
  final _logo = TextEditingController();
  final _gallery = TextEditingController();
  final _cancelHours = TextEditingController(text: '24');
  bool _enabled = false;

  static const _portalBase = 'https://funtastikpos.co.in/hotel-guest-portal.html?property=';

  @override
  void initState() {
    super.initState();
    _tabs = TabController(length: 3, vsync: this);
    _load();
  }

  @override
  void dispose() {
    _tabs.dispose();
    _slug.dispose();
    _logo.dispose();
    _gallery.dispose();
    _cancelHours.dispose();
    super.dispose();
  }

  List<Map<String, dynamic>> _maps(dynamic value) =>
      (value as List).map((e) => Map<String, dynamic>.from(e as Map)).toList();

  String get _portalUrl => '$_portalBase${Uri.encodeComponent(_slug.text.trim())}';

  void _syncForm(Map<String, dynamic> p) {
    _slug.text = p['public_booking_slug']?.toString() ?? '';
    _logo.text = p['logo_path']?.toString() ?? '';
    _gallery.text = ((p['public_gallery_urls'] as List?) ?? const []).join('\n');
    final settings = Map<String, dynamic>.from(p['settings'] as Map? ?? const {});
    final portal = Map<String, dynamic>.from(settings['guest_portal'] as Map? ?? const {});
    _cancelHours.text = (portal['free_cancellation_hours'] ?? 24).toString();
    _enabled = p['public_booking_enabled'] == true;
  }

  Future<void> _load() async {
    setState(() { _loading = true; _error = null; });
    try {
      final values = await Future.wait([
        _db.from('hotel_properties').select(
          'id,display_name,public_booking_slug,public_booking_enabled,public_gallery_urls,settings,logo_path'
        ).eq('id', widget.hotelId).single(),
        _db.from('hotel_room_types').select(
          'id,name,description,is_active,public_image_urls,public_facilities,sort_order'
        ).eq('hotel_id', widget.hotelId).order('sort_order').order('name'),
        _db.from('hotel_reservations').select(
          'id,reservation_number,guest_id,status,check_in_date,check_out_date,room_id'
        ).eq('hotel_id', widget.hotelId).order('created_at', ascending: false).limit(100),
        _db.from('hotel_guest_checkout_requests').select('*')
          .eq('hotel_id', widget.hotelId).order('requested_at', ascending: false).limit(100),
        _db.from('hotel_guests').select('id,full_name,email,phone')
          .eq('hotel_id', widget.hotelId).limit(500),
      ]);
      if (!mounted) {
        return;
      }
      final property = Map<String, dynamic>.from(values[0] as Map);
      setState(() {
        _property = property;
        _syncForm(property);
        _roomTypes = _maps(values[1]);
        _reservations = _maps(values[2]);
        _checkoutRequests = _maps(values[3]);
        _guests = _maps(values[4]);
      });
    } catch (e) {
      if (mounted) setState(() => _error = e.toString());
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  void _message(String message) {
    if (mounted) {
      ScaffoldMessenger.of(context)
        .showSnackBar(SnackBar(content: Text(message)));
    }
  }

  List<String> _httpsLines(String value, {int limit = 20}) {
    final urls = value.split('\n').map((x) => x.trim()).where((x) => x.isNotEmpty).toList();
    if (urls.length > limit) throw FormatException('Enter no more than $limit URLs.');
    for (final raw in urls) {
      final uri = Uri.tryParse(raw);
      if (uri == null || uri.scheme != 'https' || uri.host.isEmpty) {
        throw const FormatException('All image and logo URLs must be valid HTTPS URLs.');
      }
    }
    return urls;
  }

  Future<void> _saveSettings() async {
    if (_saving || _property == null) return;
    final slug = _slug.text.trim().toLowerCase();
    if (!RegExp(r'^[a-z0-9]+(?:-[a-z0-9]+)*$').hasMatch(slug)) {
      _message('Use a URL-friendly slug with lowercase letters, numbers and hyphens.');
      return;
    }
    final hours = int.tryParse(_cancelHours.text.trim());
    if (hours == null || hours < 0 || hours > 720) {
      _message('Free cancellation cutoff must be between 0 and 720 hours.');
      return;
    }
    try {
      final gallery = _httpsLines(_gallery.text, limit: 30);
      final logo = _logo.text.trim();
      if (logo.isNotEmpty) _httpsLines(logo);
      final oldSettings = Map<String, dynamic>.from(_property!['settings'] as Map? ?? const {});
      final guestPortal = Map<String, dynamic>.from(oldSettings['guest_portal'] as Map? ?? const {});
      final nextSettings = {
        ...oldSettings,
        'guest_portal': {...guestPortal, 'free_cancellation_hours': hours},
      };
      setState(() => _saving = true);
      await _db.from('hotel_properties').update({
        'public_booking_slug': slug,
        'public_booking_enabled': _enabled,
        'public_gallery_urls': gallery,
        'logo_path': logo.isEmpty ? _property!['logo_path'] : logo,
        'settings': nextSettings,
      }).eq('id', widget.hotelId);
      await _load();
      _message('Guest portal settings saved.');
    } catch (e) {
      _message('Could not save settings: $e');
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _editRoom(Map<String, dynamic> room) async {
    final description = TextEditingController(text: room['description']?.toString() ?? '');
    final images = TextEditingController(text: ((room['public_image_urls'] as List?) ?? const []).join('\n'));
    final facilities = TextEditingController(text: ((room['public_facilities'] as List?) ?? const []).join('\n'));
    final ok = await showDialog<bool>(context: context, builder: (ctx) => AlertDialog(
      title: Text('Public details · ${room['name']}'),
      content: SizedBox(width: 520, child: SingleChildScrollView(child: Column(
        mainAxisSize: MainAxisSize.min, children: [
          TextField(controller: description, maxLines: 3, maxLength: 1500,
            decoration: const InputDecoration(labelText: 'Public room description')),
          TextField(controller: images, maxLines: 4,
            decoration: const InputDecoration(labelText: 'Photo URLs (one HTTPS URL per line)')),
          TextField(controller: facilities, maxLines: 4,
            decoration: const InputDecoration(labelText: 'Facilities and amenities (one per line)')),
        ],
      ))),
      actions: [
        TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
        FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Save')),
      ],
    ));
    if (ok == true) {
      try {
        final photoUrls = _httpsLines(images.text);
        final amenities = facilities.text.split('\n').map((x) => x.trim())
          .where((x) => x.isNotEmpty).take(30).toList();
        setState(() => _saving = true);
        await _db.from('hotel_room_types').update({
          'description': description.text.trim(),
          'public_image_urls': photoUrls,
          'public_facilities': amenities,
        }).eq('hotel_id', widget.hotelId).eq('id', room['id']);
        await _load();
        _message('Public room details saved.');
      } catch (e) {
        _message('Could not save room details: $e');
      } finally {
        if (mounted) setState(() => _saving = false);
      }
    }
    description.dispose(); images.dispose(); facilities.dispose();
  }

  Map<String, dynamic>? _guestFor(String? id) {
    for (final guest in _guests) {
      if (guest['id']?.toString() == id) return guest;
    }
    return null;
  }

  Future<void> _issueAccess(Map<String, dynamic> reservation) async {
    if (_saving) return;
    setState(() => _saving = true);
    try {
      final result = Map<String, dynamic>.from(await _db.rpc(
        'hotel_guest_portal_staff_credentials',
        params: {'p_reservation_id': reservation['id']},
      ) as Map);
      var delivery = <String, dynamic>{};
      try {
        final sent = await _db.functions.invoke('hotel-guest-credentials', body: {
          'property': result['property_slug'],
          'booking_reference': result['booking_reference'],
          'access_code': result['access_code'],
        });
        if (sent.data is Map) delivery = Map<String, dynamic>.from(sent.data as Map);
      } catch (_) {
        delivery = {'delivery': {'email': 'unconfirmed', 'sms': 'unconfirmed'}};
      }
      final deliveryStatus = Map<String, dynamic>.from(delivery['delivery'] as Map? ?? const {});
      if (!mounted) return;
      await showDialog<void>(context: context, builder: (ctx) => AlertDialog(
        title: const Text('Guest portal access issued'),
        content: SelectableText(
          'Booking: ${result['booking_reference']}\n'
          'Access code: ${result['access_code']}\n\n'
          'Email: ${deliveryStatus['email'] ?? 'unconfirmed'}\n'
          'SMS: ${deliveryStatus['sms'] ?? 'unconfirmed'}\n\n'
          'Share the access code securely with the guest. It is shown only once here.'
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Close')),
          FilledButton.icon(onPressed: () {
            Clipboard.setData(ClipboardData(text: '${result['booking_reference']} / ${result['access_code']}'));
            Navigator.pop(ctx);
          }, icon: const Icon(Icons.copy), label: const Text('Copy credentials')),
        ],
      ));
      await _load();
    } catch (e) {
      _message('Could not issue guest access: $e');
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _revokeAccess(Map<String, dynamic> reservation) async {
    final yes = await showDialog<bool>(context: context, builder: (ctx) => AlertDialog(
      title: const Text('Revoke guest portal access?'),
      content: Text('The current access code for ${reservation['reservation_number']} will stop working.'),
      actions: [
        TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Keep access')),
        FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Revoke access')),
      ],
    ));
    if (yes != true) return;
    await _run(() => _db.rpc('hotel_revoke_guest_portal_access',
      params: {'p_reservation_id': reservation['id']}), 'Guest portal access revoked');
  }

  Future<void> _reviewCheckout(Map<String, dynamic> request, String decision) async {
    final note = TextEditingController();
    final ok = await showDialog<bool>(context: context, builder: (ctx) => AlertDialog(
      title: Text(decision == 'approve' ? 'Approve digital checkout' : 'Reject checkout request'),
      content: TextField(controller: note, maxLength: 1000, maxLines: 3,
        decoration: const InputDecoration(labelText: 'Staff note (optional)')),
      actions: [
        TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
        FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Confirm')),
      ],
    ));
    if (ok == true) {
      await _run(() => _db.rpc('hotel_review_guest_checkout', params: {
        'p_request_id': request['id'], 'p_decision': decision,
        'p_staff_note': note.text.trim().isEmpty ? null : note.text.trim(),
      }), 'Guest checkout request $decision' );
    }
    note.dispose();
  }

  Future<void> _run(Future<dynamic> Function() action, String success) async {
    if (_saving) return;
    setState(() => _saving = true);
    try {
      await action();
      await _load();
      _message(success);
    } catch (e) {
      _message('Operation failed: $e');
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Widget _settingsTab() {
    final url = _portalUrl;
    return ListView(padding: const EdgeInsets.all(16), children: [
      Card(child: Padding(padding: const EdgeInsets.all(16), child: Column(
        crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(_property?['display_name']?.toString() ?? 'Hotel', style: Theme.of(context).textTheme.titleLarge),
          const SizedBox(height: 12),
          TextField(controller: _slug, decoration: const InputDecoration(
            labelText: 'Public portal URL slug', prefixText: '.../hotel-guest-portal.html?property=')),
          SwitchListTile(contentPadding: EdgeInsets.zero, value: _enabled,
            onChanged: _saving ? null : (v) => setState(() => _enabled = v),
            title: const Text('Enable public guest portal and direct booking'),
            subtitle: const Text('Turn off to prevent public catalogue, booking and guest portal access.')),
          TextField(controller: _logo, decoration: const InputDecoration(labelText: 'Hotel logo HTTPS URL')),
          TextField(controller: _gallery, maxLines: 4, decoration: const InputDecoration(
            labelText: 'Property photographs (one HTTPS URL per line)')),
          TextField(controller: _cancelHours, keyboardType: TextInputType.number,
            decoration: const InputDecoration(labelText: 'Free cancellation cutoff (hours before check-in)')),
          const SizedBox(height: 12),
          SelectableText(url, style: Theme.of(context).textTheme.bodySmall),
          Wrap(spacing: 8, children: [
            FilledButton.icon(onPressed: _saving ? null : _saveSettings,
              icon: const Icon(Icons.save_outlined), label: const Text('Save portal settings')),
            OutlinedButton.icon(onPressed: () {
              Clipboard.setData(ClipboardData(text: url));
              _message('Guest portal URL copied.');
            }, icon: const Icon(Icons.copy), label: const Text('Copy URL')),
          ]),
        ],
      ))),
      Card(child: Padding(padding: const EdgeInsets.all(16), child: Column(
        crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text('Guest self-service features', style: Theme.of(context).textTheme.titleMedium),
          const SizedBox(height: 8),
          const ListTile(leading: Icon(Icons.search), title: Text('Public room catalogue and direct booking'),
            subtitle: Text('Published room types, photos, facilities, availability and booking.')),
          const ListTile(leading: Icon(Icons.login), title: Text('Digital check-in'),
            subtitle: Text('Guests submit identity and arrival details; staff review them in Hotel Operations.')),
          const ListTile(leading: Icon(Icons.receipt_long), title: Text('Guest folio and checkout'),
            subtitle: Text('Guests view charges and payments and can request checkout; staff approve the request.')),
          const ListTile(leading: Icon(Icons.room_service), title: Text('Guest service requests'),
            subtitle: Text('Staff review and progress requests in Hotel Operations.')),
          const ListTile(leading: Icon(Icons.notifications_active_outlined), title: Text('Guest notifications'),
            subtitle: Text('Booking credentials are sent through configured email/SMS delivery; delivery status is shown when issuing access.')),
        ],
      ))),
    ]);
  }

  Widget _catalogueTab() => ListView(padding: const EdgeInsets.all(16), children: [
    Text('Public room catalogue', style: Theme.of(context).textTheme.titleLarge),
    const Text('Room names and rates come from Room Types and Tariffs. Edit the public description, photographs and amenities here.'),
    const SizedBox(height: 10),
    if (_roomTypes.isEmpty) const Card(child: Padding(padding: EdgeInsets.all(16),
      child: Text('No room types found. Create room types in Room Management first.'))),
    for (final room in _roomTypes) Card(child: ListTile(
      leading: const Icon(Icons.king_bed_outlined),
      title: Text(room['name']?.toString() ?? 'Room type'),
      subtitle: Text('${room['is_active'] == true ? 'Published' : 'Inactive'} · '
        '${(room['public_image_urls'] as List? ?? const []).length} photos · '
        '${(room['public_facilities'] as List? ?? const []).length} amenities\n'
        '${room['description'] ?? ''}'),
      isThreeLine: true,
      trailing: IconButton(tooltip: 'Edit public room details',
        onPressed: _saving ? null : () => _editRoom(room),
        icon: const Icon(Icons.edit_outlined)),
    )),
  ]);

  Widget _accessTab() => ListView(padding: const EdgeInsets.all(16), children: [
    Text('Guest reservation access', style: Theme.of(context).textTheme.titleLarge),
    const Text('Issue or replace one-time guest portal credentials. Reissuing credentials invalidates the previous code.'),
    const SizedBox(height: 8),
    if (_reservations.isEmpty) const Card(child: Padding(padding: EdgeInsets.all(16),
      child: Text('No reservations are available.'))),
    for (final reservation in _reservations) Builder(builder: (context) {
      final guest = _guestFor(reservation['guest_id']?.toString());
      return Card(child: ListTile(
        leading: const Icon(Icons.person_outline),
        title: Text('${reservation['reservation_number']} · ${guest?['full_name'] ?? 'Guest'}'),
        subtitle: Text('${reservation['status']} · ${reservation['check_in_date']} → ${reservation['check_out_date']}'
          '${guest?['email'] == null ? '' : '\n${guest?['email']}'}'),
        isThreeLine: true,
        trailing: PopupMenuButton<String>(
          enabled: !_saving,
          onSelected: (v) => v == 'issue' ? _issueAccess(reservation) : _revokeAccess(reservation),
          itemBuilder: (_) => const [
            PopupMenuItem(value: 'issue', child: Text('Issue / replace access code')),
            PopupMenuItem(value: 'revoke', child: Text('Revoke access')),
          ],
        ),
      ));
    }),
    const Divider(height: 28),
    Text('Guest checkout requests', style: Theme.of(context).textTheme.titleLarge),
    if (_checkoutRequests.isEmpty) const Padding(padding: EdgeInsets.all(12),
      child: Text('No guest checkout requests.')),
    for (final request in _checkoutRequests) Card(child: ListTile(
      leading: const Icon(Icons.logout_outlined),
      title: Text('Checkout · ${_reservations.firstWhere(
        (r) => r['id'] == request['reservation_id'],
        orElse: () => {'reservation_number': 'Reservation'},
      )['reservation_number']}'),
      subtitle: Text('${request['status']} · ${request['requested_at']}'
        '${request['guest_note'] == null ? '' : '\n${request['guest_note']}'}'),
      isThreeLine: true,
      trailing: request['status'] == 'pending' ? Wrap(children: [
        IconButton(tooltip: 'Approve checkout', onPressed: _saving ? null : () => _reviewCheckout(request, 'approve'),
          icon: const Icon(Icons.check_circle_outline)),
        IconButton(tooltip: 'Reject checkout', onPressed: _saving ? null : () => _reviewCheckout(request, 'reject'),
          icon: const Icon(Icons.cancel_outlined)),
      ]) : const Icon(Icons.verified_outlined),
    )),
    const SizedBox(height: 12),
    const Text('Digital check-in submissions and active guest service requests are managed in Hotel Operations.'),
  ]);

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Guest Portal & Self-Service'),
      actions: [IconButton(onPressed: _loading || _saving ? null : _load,
        icon: const Icon(Icons.refresh))],
      bottom: TabBar(controller: _tabs, isScrollable: true, tabs: const [
        Tab(text: 'Portal Settings'), Tab(text: 'Room Catalogue'), Tab(text: 'Guest Access'),
      ])),
    body: _loading ? const Center(child: CircularProgressIndicator())
      : _error != null ? Center(child: Padding(padding: const EdgeInsets.all(20), child: Column(
          mainAxisSize: MainAxisSize.min, children: [
            Text('Unable to load guest portal: $_error'),
            FilledButton(onPressed: _load, child: const Text('Retry')),
          ])))
      : TabBarView(controller: _tabs, children: [
          _settingsTab(), _catalogueTab(), _accessTab(),
        ]),
  );
}
