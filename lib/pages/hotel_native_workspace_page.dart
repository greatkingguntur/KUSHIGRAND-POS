import 'dart:convert';
import 'dart:math';

// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:supabase_flutter/supabase_flutter.dart' as sb;

import '../data/app_database.dart';
import '../data/hotel_workspace_repository.dart';

/// Native Flutter workspace for hotel operations. All editable records are
/// stored locally with a durable sync outbox event by HotelWorkspaceRepository.
class HotelNativeWorkspacePage extends StatefulWidget {
  const HotelNativeWorkspacePage({
    super.key,
    required this.title,
    required this.hotelId,
    required this.entityType,
    required this.restaurantId,
    this.initialRecordId,
  });

  final String title;
  final String hotelId;
  final String restaurantId;
  final String entityType;
  final String? initialRecordId;

  @override
  State<HotelNativeWorkspacePage> createState() => _HotelNativeWorkspacePageState();
}

class _HotelNativeWorkspacePageState extends State<HotelNativeWorkspacePage> {
  final _repository = HotelWorkspaceRepository(AppDatabase.instance);
  late Future<List<Map<String, Object?>>> _records;
  bool _showFloorLayout = false;
  DateTime _reservationMonth = DateTime(DateTime.now().year, DateTime.now().month, 1);
  DateTime? _selectedReservationDate = DateTime.now();
  String _reservationStatusFilter = '';
  final Map<String, Offset> _layoutPositions = {};
  final TextEditingController _guestSearchController = TextEditingController();
  String _guestSortOrder = 'name';
  bool _showArchivedGuests = false;

  static const _requiredFields = <String, List<String>>{
    'hotel_property': ['display_name'],
    'hotel_room': ['room_number', 'building_id', 'floor_id', 'room_type_id'],
    'hotel_amenity': ['name', 'category'],
    'hotel_tariff': ['name', 'code', 'room_type_id', 'base_rate'],
    'hotel_guest': ['full_name'],
    'hotel_room_type': ['name', 'code', 'max_adults', 'max_children', 'base_occupancy'],
    'hotel_building': ['name'],
    'hotel_floor': ['building_id', 'name', 'floor_number'],
    'hotel_housekeeping_task': ['room_id', 'task_type', 'status'],
    'hotel_maintenance_request': ['room_id', 'title', 'priority', 'status'],
    'hotel_maintenance_work_order': ['work_order_number', 'title', 'status', 'priority', 'category'],
    'hotel_guest_folio': ['reservation_id', 'guest_id', 'status', 'currency_code'],
    'hotel_folio_charge': ['folio_id', 'description', 'amount', 'charge_type'],
    'hotel_folio_payment': ['folio_id', 'amount', 'payment_method'],
    'hotel_room_allocation': ['reservation_id', 'room_id', 'status'],
  };

  static const _fields = <String, List<String>>{
    'hotel_property': ['display_name', 'legal_name', 'property_code', 'description', 'phone', 'email', 'website', 'address_line1', 'address_line2', 'city', 'state', 'postal_code', 'country', 'timezone', 'currency_code', 'check_in_time', 'check_out_time', 'tax_registration_number', 'invoice_prefix', 'invoice_footer', 'logo_path', 'settings'],
    'hotel_room': ['room_number', 'room_name', 'building_id', 'floor_id', 'room_type_id', 'operational_status', 'housekeeping_status', 'capacity', 'amenities', 'image_urls', 'description', 'layout_x', 'layout_y', 'layout_width', 'layout_height', 'layout_rotation', 'tariff_paise', 'tariff_basis', 'notes'],
    'hotel_amenity': ['name', 'category', 'icon'],
    'hotel_tariff': ['room_type_id', 'name', 'code', 'rate_plan', 'base_rate', 'extra_adult_rate', 'extra_child_rate', 'tax_inclusive', 'valid_from', 'valid_to', 'days_of_week'],
    'hotel_guest': ['full_name', 'email', 'phone', 'address', 'city', 'state', 'postal_code', 'country', 'date_of_birth', 'nationality', 'preferred_language', 'company_name', 'emergency_contact_name', 'emergency_contact_phone', 'gender', 'id_document_type', 'id_document_reference', 'accessibility_notes', 'notes'],
    'hotel_reservation': ['guest_id', 'check_in_date', 'check_out_date', 'status', 'source'],
    'hotel_room_type': ['name', 'code', 'description', 'max_adults', 'max_children', 'bed_configuration', 'base_occupancy', 'size_sqft'],
    'hotel_building': ['name', 'code', 'description', 'sort_order'],
    'hotel_floor': ['building_id', 'name', 'floor_number', 'sort_order'],
    'hotel_housekeeping_task': ['room_id', 'task_type', 'status', 'priority', 'notes'],
    'hotel_maintenance_request': ['room_id', 'title', 'description', 'priority', 'status'],
    'hotel_maintenance_work_order': ['work_order_number', 'title', 'issue_description', 'status', 'priority', 'category', 'estimated_cost', 'actual_cost', 'resolution_notes'],
    'hotel_guest_folio': ['reservation_id', 'guest_id', 'status', 'currency_code'],
    'hotel_folio_charge': ['folio_id', 'description', 'amount', 'charge_type'],
    'hotel_folio_payment': ['folio_id', 'amount', 'payment_method', 'reference'],
    'hotel_room_allocation': ['reservation_id', 'room_id', 'status'],
  };

  @override
  void initState() {
    super.initState();
    _records = _load();
    if (widget.initialRecordId != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _openInitialRecord());
    }
  }

  Future<void> _openInitialRecord() async {
    final id = widget.initialRecordId;
    if (id == null || !mounted) {
      return;
    }
    try {
      // Let the workspace's initial local snapshot load complete before opening
      // the requested record. This avoids racing the first FutureBuilder query
      // when a room is opened immediately after navigation.
      await _records;
      if (!mounted) return;
      final record = await _repository.get(
        entityType: widget.entityType,
        entityId: id,
        hotelId: widget.hotelId,
      );
      if (record == null) {
        throw StateError('The requested ${widget.entityType} record was not found in this hotel.');
      }
      if (mounted) await _edit(record);
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Unable to open room: $error')),
        );
      }
    }
  }

  Future<List<Map<String, Object?>>> _load() => _repository.listForHotel(
    entityType: widget.entityType,
    hotelId: widget.hotelId,
  );

  Future<void> _refresh() async {
    setState(() => _records = _load());
    await _records;
  }

  String _newId() {
    final r = Random.secure();
    final b = List<int>.generate(16, (_) => r.nextInt(256));
    b[6] = (b[6] & 15) | 64;
    b[8] = (b[8] & 63) | 128;
    final h = b.map((v) => v.toRadixString(16).padLeft(2, '0')).join();
    return '${h.substring(0,8)}-${h.substring(8,12)}-${h.substring(12,16)}-${h.substring(16,20)}-${h.substring(20)}';
  }

  String _dateOnly(DateTime value) =>
      '${value.year.toString().padLeft(4, '0')}-${value.month.toString().padLeft(2, '0')}-${value.day.toString().padLeft(2, '0')}';

  Future<void> _editReservation([Map<String, Object?>? existing]) async {
    if (!mounted) return;
    try {
      final guests = await _repository.listForHotel(
        entityType: 'hotel_guest', hotelId: widget.hotelId,
      );
      final guestOptions = List<Map<String, Object?>>.from(guests);
      final roomTypes = await _repository.listForHotel(
        entityType: 'hotel_room_type', hotelId: widget.hotelId,
      );
      final rooms = await _repository.listForHotel(
        entityType: 'hotel_room', hotelId: widget.hotelId,
      );
      final reservations = await _repository.listForHotel(
        entityType: 'hotel_reservation', hotelId: widget.hotelId,
      );
      final allocations = await _repository.listForHotel(
        entityType: 'hotel_room_allocation', hotelId: widget.hotelId,
      );
      final tariffs = await _repository.listForHotel(
        entityType: 'hotel_tariff', hotelId: widget.hotelId,
      );
      if (!mounted) return;

      String? guestId = (existing?['guest_id'] ?? existing?['primary_guest_id'])?.toString();
      String? roomTypeId = existing?['room_type_id']?.toString();
      final existingReservationId = existing?['id']?.toString();
      final existingRoomAllocations = allocations.where((allocation) =>
        allocation['reservation_id']?.toString() == existingReservationId &&
        allocation['is_active'] != false && allocation['is_active'] != 0,
      ).toList();
      final selectedRoomIds = <String>{
        if (existing?['room_id']?.toString().isNotEmpty == true)
          existing!['room_id'].toString(),
        ...existingRoomAllocations.map((allocation) => allocation['room_id']?.toString() ?? '')
          .where((id) => id.isNotEmpty),
      };
      selectedRoomIds.removeWhere((id) => !rooms.any((room) => room['id']?.toString() == id));
      var requestedRoomCount = int.tryParse(existing?['rooms_count']?.toString() ?? '') ?? 1;
      if (requestedRoomCount < selectedRoomIds.length) {
        requestedRoomCount = selectedRoomIds.length;
      }
      var checkIn = DateTime.tryParse(existing?['check_in_date']?.toString() ?? '') ??
          DateTime.now().add(const Duration(days: 1));
      var checkOut = DateTime.tryParse(existing?['check_out_date']?.toString() ?? '') ??
          DateTime.now().add(const Duration(days: 2));
      var adults = int.tryParse(existing?['adults']?.toString() ?? '') ?? 1;
      var children = int.tryParse(existing?['children']?.toString() ?? '') ?? 0;
      var source = existing?['source']?.toString() ?? 'walk_in';
      String? tariffId = existing?['tariff_id']?.toString();
      var earlyCheckIn = existing?['early_check_in_requested'] == true || existing?['early_check_in_requested'] == 1;
      var quoteSnapshot = <String, Object?>{};
      final packageAmount = TextEditingController(text: (existing?['package_amount'] ?? 0).toString());
      final discountAmount = TextEditingController(text: (existing?['discount_amount'] ?? 0).toString());
      final taxRate = TextEditingController(text: (existing?['tax_rate'] ?? 0).toString());
      final bookingReference = TextEditingController(text: existing?['booking_reference']?.toString() ?? '');
      final requests = TextEditingController(text: existing?['special_requests']?.toString() ?? '');
      final notes = TextEditingController(text: existing?['internal_notes']?.toString() ?? '');

      // Do not allow stale selections when local reference records are absent.
      if (!guests.any((g) => g['id']?.toString() == guestId)) {
        guestId = null;
      }
      if (!roomTypes.any((t) => t['id']?.toString() == roomTypeId)) roomTypeId = null;
      if (!tariffs.any((t) => t['id']?.toString() == tariffId)) tariffId = null;
      try {
        final result = await showDialog<Map<String, Object?>>(
          context: context,
          builder: (dialogContext) => StatefulBuilder(
            builder: (context, setDialogState) {
              bool isRoomAvailable(Map<String, Object?> room) {
                final candidateId = room['id']?.toString();
                if (candidateId == null || candidateId.isEmpty) return false;
                final isAlreadyAssignedHere =
                    existing?['room_id']?.toString() == candidateId ||
                    existingRoomAllocations.any(
                      (allocation) => allocation['room_id']?.toString() == candidateId,
                    );
                final operational = room['operational_status']?.toString().toLowerCase();
                final housekeeping = room['housekeeping_status']?.toString().toLowerCase();
                if (!isAlreadyAssignedHere &&
                    (const {'maintenance', 'blocked', 'occupied', 'cleaning', 'out_of_order'}
                        .contains(operational) ||
                     const {'dirty', 'in_progress', 'out_of_order'}
                        .contains(housekeeping))) {
                  return false;
                }
                bool overlaps(Map<String, Object?> record) {
                  final start = DateTime.tryParse(record['check_in_date']?.toString() ?? '');
                  final end = DateTime.tryParse(record['check_out_date']?.toString() ?? '');
                  return start != null && end != null &&
                      checkIn.isBefore(end) && start.isBefore(checkOut);
                }

                final reservationConflict = reservations.any((reservation) {
                  if (reservation['id']?.toString() == existing?['id']?.toString()) {
                    return false;
                  }
                  final status = reservation['status']?.toString();
                  return reservation['room_id']?.toString() == candidateId &&
                      const {'pending', 'confirmed', 'checked_in'}.contains(status) &&
                      overlaps(reservation);
                });
                if (reservationConflict) return false;

                final allocationConflict = allocations.any((allocation) {
                  if (allocation['reservation_id']?.toString() ==
                      existing?['id']?.toString()) {
                    return false;
                  }
                  return allocation['room_id']?.toString() == candidateId &&
                      allocation['is_active'] != false &&
                      allocation['is_active'] != 0 &&
                      overlaps(allocation);
                });
                return !allocationConflict;
              }

              final matchingRooms = rooms.where((room) =>
                roomTypeId == null ||
                room['room_type_id']?.toString() == roomTypeId ||
                room['room_type']?.toString() == roomTypeId).toList();
              final selectedRoomsUnavailable = selectedRoomIds.any((selectedId) {
                final selected = matchingRooms.where(
                  (room) => room['id']?.toString() == selectedId,
                );
                return selected.isEmpty || !isRoomAvailable(selected.first);
              });
              return AlertDialog(
                title: Text(existing == null ? 'New reservation' : 'Edit reservation'),
                content: SizedBox(
                  width: 520,
                  child: SingleChildScrollView(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        DropdownButtonFormField<String>(
                          initialValue: guestId,
                          isExpanded: true,
                          decoration: const InputDecoration(labelText: 'Guest', border: OutlineInputBorder()),
                          items: guestOptions.map((guest) => DropdownMenuItem(
                            value: guest['id']?.toString(),
                            child: Text(guest['full_name']?.toString() ?? 'Unnamed guest', overflow: TextOverflow.ellipsis),
                          )).where((item) => item.value != null).toList(),
                          onChanged: (value) => setDialogState(() => guestId = value),
                        ),
                        Align(
                          alignment: Alignment.centerLeft,
                          child: TextButton.icon(
                            icon: const Icon(Icons.person_add_alt_1),
                            label: const Text('Create guest during booking'),
                            onPressed: () async {
                              final nameController = TextEditingController();
                              final phoneController = TextEditingController();
                              final emailController = TextEditingController();
                              try {
                                final details = await showDialog<Map<String, String>>(
                                  context: dialogContext,
                                  builder: (guestDialogContext) => AlertDialog(
                                    title: const Text('Create guest profile'),
                                    content: SizedBox(
                                      width: 420,
                                      child: Column(
                                        mainAxisSize: MainAxisSize.min,
                                        children: [
                                          TextField(
                                            controller: nameController,
                                            autofocus: true,
                                            textCapitalization: TextCapitalization.words,
                                            decoration: const InputDecoration(
                                              labelText: 'Full name *',
                                              border: OutlineInputBorder(),
                                            ),
                                          ),
                                          const SizedBox(height: 12),
                                          TextField(
                                            controller: phoneController,
                                            keyboardType: TextInputType.phone,
                                            decoration: const InputDecoration(
                                              labelText: 'Phone',
                                              border: OutlineInputBorder(),
                                            ),
                                          ),
                                          const SizedBox(height: 12),
                                          TextField(
                                            controller: emailController,
                                            keyboardType: TextInputType.emailAddress,
                                            decoration: const InputDecoration(
                                              labelText: 'Email',
                                              border: OutlineInputBorder(),
                                            ),
                                          ),
                                        ],
                                      ),
                                    ),
                                    actions: [
                                      TextButton(
                                        onPressed: () => Navigator.of(guestDialogContext).pop(),
                                        child: const Text('Cancel'),
                                      ),
                                      FilledButton(
                                        onPressed: () {
                                          if (nameController.text.trim().isEmpty) {
                                            ScaffoldMessenger.of(context).showSnackBar(
                                              const SnackBar(content: Text('Enter the guest name.')),
                                            );
                                            return;
                                          }
                                          Navigator.of(guestDialogContext).pop({
                                            'full_name': nameController.text.trim(),
                                            'phone': phoneController.text.trim(),
                                            'email': emailController.text.trim(),
                                          });
                                        },
                                        child: const Text('Create guest'),
                                      ),
                                    ],
                                  ),
                                );
                                if (details == null || !mounted) return;
                                final id = _newId();
                                final now = DateTime.now().toUtc().toIso8601String();
                                final guest = <String, Object?>{
                                  'id': id,
                                  'hotel_id': widget.hotelId,
                                  'restaurant_id': widget.restaurantId,
                                  'full_name': details['full_name'],
                                  'phone': details['phone'],
                                  'email': details['email'],
                                  'created_at': now,
                                  'updated_at': now,
                                };
                                await _repository.save(
                                  entityType: 'hotel_guest',
                                  entityId: id,
                                  hotelId: widget.hotelId,
                                  payload: guest,
                                );
                                if (!mounted || !context.mounted) return;
                                setDialogState(() {
                                  guestOptions.add(guest);
                                  guestId = id;
                                });
                                ScaffoldMessenger.of(context).showSnackBar(
                                  const SnackBar(content: Text('Guest created and queued for synchronization.')),
                                );
                              } catch (error) {
                                if (mounted && context.mounted) {
                                  ScaffoldMessenger.of(context).showSnackBar(
                                    SnackBar(content: Text('Unable to create guest: $error')),
                                  );
                                }
                              } finally {
                                nameController.dispose();
                                phoneController.dispose();
                                emailController.dispose();
                              }
                            },
                          ),
                        ),
                        const SizedBox(height: 12),
                        DropdownButtonFormField<String>(
                          initialValue: roomTypeId,
                          isExpanded: true,
                          decoration: const InputDecoration(labelText: 'Room type', border: OutlineInputBorder()),
                          items: roomTypes.map((type) => DropdownMenuItem(
                            value: type['id']?.toString(),
                            child: Text(type['name']?.toString() ?? 'Unnamed room type'),
                          )).where((item) => item.value != null).toList(),
                          onChanged: existing == null ? (value) => setDialogState(() { roomTypeId = value; selectedRoomIds.clear(); tariffId = null; quoteSnapshot = {}; }) : null,
                        ),
                        const SizedBox(height: 12),
                        DropdownButtonFormField<int>(
                          initialValue: requestedRoomCount,
                          decoration: const InputDecoration(labelText: 'Rooms requested', border: OutlineInputBorder()),
                          items: List.generate(20 - (selectedRoomIds.isEmpty ? 1 : selectedRoomIds.length) + 1,
                            (index) {
                              final count = (selectedRoomIds.isEmpty ? 1 : selectedRoomIds.length) + index;
                              return DropdownMenuItem(value: count, child: Text('$count'));
                            },
                          ),
                          onChanged: (value) {
                            if (value != null) {
                              setDialogState(() { requestedRoomCount = value; quoteSnapshot = {}; });
                            }
                          },
                        ),
                        const SizedBox(height: 8),
                        Text(
                          'Select up to $requestedRoomCount rooms of this room type. Leave all unselected to allocate later.',
                          style: Theme.of(context).textTheme.bodySmall,
                        ),
                        ...matchingRooms.where((room) =>
                          isRoomAvailable(room) ||
                          selectedRoomIds.contains(room['id']?.toString()),
                        ).map((room) {
                          final id = room['id']?.toString();
                          if (id == null || id.isEmpty) return const SizedBox.shrink();
                          final selected = selectedRoomIds.contains(id);
                          final isCheckedIn = existing?['status']?.toString() == 'checked_in';
                          return CheckboxListTile(
                            dense: true,
                            contentPadding: EdgeInsets.zero,
                            value: selected,
                            title: Text('Room ${room['room_number'] ?? '—'}'),
                            subtitle: Text(
                              selected
                                  ? (isCheckedIn
                                      ? 'Assigned · release after checkout'
                                      : 'Assigned · tap to release')
                                  : 'Available',
                            ),
                            onChanged: isCheckedIn && selected
                                ? null
                                : (checked) {
                                    setDialogState(() {
                                      if (checked == true &&
                                          selectedRoomIds.length < requestedRoomCount) {
                                        selectedRoomIds.add(id);
                                      } else if (checked != true) {
                                        selectedRoomIds.remove(id);
                                      }
                                    });
                                  },
                          );
                        }),
                        if (matchingRooms.isEmpty) ...[
                          const SizedBox(height: 8),
                          const Text('No rooms match this room type.', style: TextStyle(color: Colors.orange)),
                        ],
                        if (selectedRoomsUnavailable || selectedRoomIds.length > requestedRoomCount) ...[
                          const SizedBox(height: 8),
                          const Text(
                            'A selected room is no longer available or the selected count exceeds the requested rooms. Review the selection.',
                            style: TextStyle(color: Colors.red),
                          ),
                        ],
                        const SizedBox(height: 12),
                        OutlinedButton.icon(
                          icon: const Icon(Icons.calendar_today),
                          label: Text('Check-in: ${_dateOnly(checkIn)}'),
                          onPressed: () async {
                            final picked = await showDatePicker(
                              context: dialogContext,
                              initialDate: checkIn,
                              firstDate: DateTime.now().subtract(const Duration(days: 365)),
                              lastDate: DateTime.now().add(const Duration(days: 3650)),
                            );
                            if (picked != null) {
                              setDialogState(() {
                                quoteSnapshot = {};
                                checkIn = DateTime(picked.year, picked.month, picked.day);
                                if (!checkOut.isAfter(checkIn)) {
                                  checkOut = checkIn.add(const Duration(days: 1));
                                }
                              });
                            }
                          },
                        ),
                        OutlinedButton.icon(
                          icon: const Icon(Icons.event_available),
                          label: Text('Check-out: ${_dateOnly(checkOut)}'),
                          onPressed: () async {
                            final picked = await showDatePicker(
                              context: dialogContext,
                              initialDate: checkOut.isAfter(checkIn) ? checkOut : checkIn.add(const Duration(days: 1)),
                              firstDate: checkIn.add(const Duration(days: 1)),
                              lastDate: DateTime.now().add(const Duration(days: 3650)),
                            );
                            if (picked != null) setDialogState(() { checkOut = DateTime(picked.year, picked.month, picked.day); quoteSnapshot = {}; });
                          },
                        ),
                        const SizedBox(height: 12),
                        DropdownButtonFormField<int>(
                          initialValue: adults,
                          decoration: const InputDecoration(labelText: 'Adults', border: OutlineInputBorder()),
                          items: List.generate(20, (i) => i + 1).map((v) => DropdownMenuItem(value: v, child: Text('$v'))).toList(),
                          onChanged: (v) => setDialogState(() { adults = v ?? 1; quoteSnapshot = {}; }),
                        ),
                        const SizedBox(height: 12),
                        DropdownButtonFormField<int>(
                          initialValue: children,
                          decoration: const InputDecoration(labelText: 'Children', border: OutlineInputBorder()),
                          items: List.generate(21, (i) => i).map((v) => DropdownMenuItem(value: v, child: Text('$v'))).toList(),
                          onChanged: (v) => setDialogState(() { children = v ?? 0; quoteSnapshot = {}; }),
                        ),
                        const SizedBox(height: 12),
                        DropdownButtonFormField<String>(
                          initialValue: tariffId,
                          isExpanded: true,
                          decoration: const InputDecoration(labelText: 'Tariff / rate plan', border: OutlineInputBorder()),
                          items: tariffs.where((t) => roomTypeId != null && t['room_type_id']?.toString() == roomTypeId && t['is_active'] != false && t['is_active'] != 0).map((t) => DropdownMenuItem(
                            value: t['id']?.toString(),
                            child: Text('${t['name'] ?? t['code'] ?? 'Tariff'} · ${t['rate_plan'] ?? 'Standard plan'} · ₹${t['base_rate'] ?? 0} / night', overflow: TextOverflow.ellipsis),
                          )).where((item) => item.value != null).toList(),
                          onChanged: (value) => setDialogState(() { tariffId = value; quoteSnapshot = {}; earlyCheckIn = false; }),
                        ),
                        const SizedBox(height: 8),
                        TextField(controller: packageAmount, keyboardType: const TextInputType.numberWithOptions(decimal: true), onChanged: (_) => setDialogState(() => quoteSnapshot = {}), decoration: const InputDecoration(labelText: 'Package / add-on amount', border: OutlineInputBorder())),
                        const SizedBox(height: 8),
                        TextField(controller: discountAmount, keyboardType: const TextInputType.numberWithOptions(decimal: true), onChanged: (_) => quoteSnapshot = {}, decoration: const InputDecoration(labelText: 'Discount amount', border: OutlineInputBorder())),
                        const SizedBox(height: 8),
                        TextField(controller: taxRate, keyboardType: const TextInputType.numberWithOptions(decimal: true), onChanged: (_) => quoteSnapshot = {}, decoration: const InputDecoration(labelText: 'Tax rate (%)', border: OutlineInputBorder())),
                        Builder(builder: (context) {
                          final matches = tariffs.where((t) => t['id']?.toString() == tariffId);
                          final tariff = matches.isEmpty ? null : matches.first;
                          final enabled = tariff?['early_check_in_enabled'] == true || tariff?['early_check_in_enabled'] == 1;
                          final fee = (tariff?['early_check_in_fee'] as num?)?.toDouble() ?? 0;
                          return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                            CheckboxListTile(contentPadding: EdgeInsets.zero, title: const Text('Request early check-in'), subtitle: Text(enabled ? 'Fee ₹${(fee * requestedRoomCount).toStringAsFixed(2)} for $requestedRoomCount room(s)' : 'Not available on selected tariff'), value: earlyCheckIn && enabled, onChanged: enabled ? (value) => setDialogState(() { earlyCheckIn = value ?? false; quoteSnapshot = {}; }) : null),
                            OutlinedButton.icon(icon: const Icon(Icons.calculate_outlined), label: const Text('Calculate reservation quote'), onPressed: tariff == null || !checkOut.isAfter(checkIn) ? null : () async {
                              final nights = checkOut.difference(checkIn).inDays;
                              final validFrom = DateTime.tryParse(tariff['valid_from']?.toString() ?? '');
                              final validTo = DateTime.tryParse(tariff['valid_to']?.toString() ?? '');
                              final lastNight = checkOut.subtract(const Duration(days: 1));
                              if ((validFrom != null && checkIn.isBefore(validFrom)) ||
                                  (validTo != null && lastNight.isAfter(validTo))) {
                                ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('The selected tariff does not cover the full stay dates.')));
                                return;
                              }
                              final allowedDays = tariff['days_of_week'] is List
                                  ? (tariff['days_of_week'] as List).map((day) => int.tryParse(day.toString()) ?? -1).toSet()
                                  : const {0, 1, 2, 3, 4, 5, 6};
                              for (var night = checkIn; night.isBefore(checkOut); night = night.add(const Duration(days: 1))) {
                                if (!allowedDays.contains(night.weekday % 7)) {
                                  ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('The selected tariff is not valid for every night of this stay.')));
                                  return;
                                }
                              }
                              final baseRate = (tariff['base_rate'] as num?)?.toDouble() ?? 0;
                              final extraAdultRate = (tariff['extra_adult_rate'] as num?)?.toDouble() ?? 0;
                              final extraChildRate = (tariff['extra_child_rate'] as num?)?.toDouble() ?? 0;
                              final roomType = roomTypes.firstWhere((t) => t['id']?.toString() == roomTypeId);
                              final occupancy = (roomType['base_occupancy'] as num?)?.toInt() ?? 1;
                              final extraAdults = max(adults - occupancy * requestedRoomCount, 0);
                              final package = double.tryParse(packageAmount.text) ?? 0;
                              final discount = double.tryParse(discountAmount.text) ?? 0;
                              final rate = double.tryParse(taxRate.text) ?? 0;
                              if (package < 0 || discount < 0 || rate < 0 || rate > 100) {
                                ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Package and discount must be non-negative; tax must be between 0 and 100%.')));
                                return;
                              }
                              final maxAdults = (roomType['max_adults'] as num?)?.toInt() ?? 20;
                              final maxChildren = (roomType['max_children'] as num?)?.toInt() ?? 20;
                              if (adults > maxAdults * requestedRoomCount || children > maxChildren * requestedRoomCount) {
                                ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Guest count exceeds the selected room type capacity.')));
                                return;
                              }
                              final earlyFee = earlyCheckIn && enabled ? fee * requestedRoomCount : 0;
                              final subtotal = (baseRate * requestedRoomCount + extraAdultRate * extraAdults + extraChildRate * children) * nights;
                              final taxable = max(subtotal + package + earlyFee - discount, 0);
                              final inclusive = tariff['tax_inclusive'] == true || tariff['tax_inclusive'] == 1;
                              final tax = inclusive ? (rate == 0 ? 0 : taxable * rate / (100 + rate)) : taxable * rate / 100;
                              final localQuote = <String, Object?>{'nights': nights, 'nightly_room_rate': baseRate, 'room_subtotal': subtotal, 'package_amount': package, 'early_check_in_fee': earlyFee, 'discount_amount': discount, 'tax_rate': rate, 'tax_amount': tax, 'tax_inclusive': inclusive, 'total_amount': inclusive ? taxable : taxable + tax, 'currency_code': 'INR'};
                              try {
                                final raw = await sb.Supabase.instance.client.rpc('hotel_quote_reservation', params: {
                                  'p_hotel_id': widget.hotelId, 'p_tariff_id': tariffId,
                                  'p_check_in': _dateOnly(checkIn), 'p_check_out': _dateOnly(checkOut),
                                  'p_room_count': requestedRoomCount, 'p_adults': adults, 'p_children': children,
                                  'p_discount_amount': discount, 'p_tax_rate': rate,
                                  'p_package_amount': package, 'p_early_check_in': earlyCheckIn,
                                });
                                quoteSnapshot = raw is Map ? Map<String, Object?>.from(raw) : localQuote;
                              } catch (_) { quoteSnapshot = localQuote; }
                              if (mounted && context.mounted) setDialogState(() {});
                            }),
                            if (quoteSnapshot.isNotEmpty) Card(child: Padding(padding: const EdgeInsets.all(12), child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                              const Text('Quote breakdown', style: TextStyle(fontWeight: FontWeight.bold)),
                              Text('${quoteSnapshot['nights']} night(s) · Room ₹${quoteSnapshot['room_subtotal']}'),
                              Text('Package ₹${quoteSnapshot['package_amount']} · Early check-in ₹${quoteSnapshot['early_check_in_fee']}'),
                              Text('Discount −₹${quoteSnapshot['discount_amount']} · Tax ₹${quoteSnapshot['tax_amount']}'),
                              Text('Total ₹${quoteSnapshot['total_amount']} ${quoteSnapshot['currency_code'] ?? 'INR'}', style: const TextStyle(fontWeight: FontWeight.bold)),
                            ]))),
                          ]);
                        }),
                        const SizedBox(height: 12),
                        TextField(controller: bookingReference, decoration: const InputDecoration(labelText: 'External booking reference (OTA / website / corporate)', border: OutlineInputBorder())),
                        const SizedBox(height: 12),
                        DropdownButtonFormField<String>(
                          initialValue: source,
                          decoration: const InputDecoration(labelText: 'Booking source', border: OutlineInputBorder()),
                          items: const [
                            DropdownMenuItem(value: 'walk_in', child: Text('Walk-in')),
                            DropdownMenuItem(value: 'phone', child: Text('Phone')),
                            DropdownMenuItem(value: 'website', child: Text('Website')),
                            DropdownMenuItem(value: 'ota', child: Text('OTA')),
                            DropdownMenuItem(value: 'corporate', child: Text('Corporate')),
                            DropdownMenuItem(value: 'other', child: Text('Other')),
                          ],
                          onChanged: (v) => setDialogState(() => source = v ?? 'walk_in'),
                        ),
                        const SizedBox(height: 12),
                        TextField(controller: requests, maxLines: 2, decoration: const InputDecoration(labelText: 'Special requests', border: OutlineInputBorder())),
                        const SizedBox(height: 12),
                        TextField(controller: notes, maxLines: 2, decoration: const InputDecoration(labelText: 'Internal notes', border: OutlineInputBorder())),
                        if (guests.isEmpty || roomTypes.isEmpty) ...[
                          const SizedBox(height: 12),
                          const Text('Add at least one guest and one room type before creating a reservation.', style: TextStyle(color: Colors.red)),
                        ],
                      ],
                    ),
                  ),
                ),
                actions: [
                  TextButton(onPressed: () => Navigator.of(dialogContext).pop(), child: const Text('Cancel')),
                  FilledButton(
                    onPressed: guests.isEmpty || roomTypes.isEmpty || tariffs.isEmpty || guestId == null || roomTypeId == null || tariffId == null || quoteSnapshot.isEmpty || !checkOut.isAfter(checkIn) || selectedRoomsUnavailable || selectedRoomIds.length > requestedRoomCount
                      ? null
                      : () => Navigator.of(dialogContext).pop({
                        'guest_id': guestId,
                        'primary_guest_id': guestId,
                        'room_type_id': roomTypeId,
                        'tariff_id': tariffId,
                        'package_amount': double.tryParse(packageAmount.text) ?? 0,
                        'discount_amount': double.tryParse(discountAmount.text) ?? 0,
                        'tax_rate': double.tryParse(taxRate.text) ?? 0,
                        'early_check_in_requested': earlyCheckIn,
                        'early_check_in_fee': quoteSnapshot['early_check_in_fee'] ?? 0,
                        'nightly_rate': quoteSnapshot['nightly_room_rate'] ?? 0,
                        'tax_amount': quoteSnapshot['tax_amount'] ?? 0,
                        'total_amount': quoteSnapshot['total_amount'] ?? 0,
                        'quote_snapshot': quoteSnapshot,
                        'room_id': selectedRoomIds.isEmpty ? null : selectedRoomIds.first,
                        'check_in_date': _dateOnly(checkIn),
                        'check_out_date': _dateOnly(checkOut),
                        'adults': adults,
                        'children': children,
                        'source': source,
                        'booking_reference': bookingReference.text.trim().isEmpty ? null : bookingReference.text.trim(),
                        'special_requests': requests.text.trim(),
                        'internal_notes': notes.text.trim(),
                      }),
                    child: const Text('Save reservation'),
                  ),
                ],
              );
            },
          ),
        );
        if (result == null || !mounted) return;
        final id = widget.entityType == 'hotel_property' ? widget.hotelId : (existing?['id']?.toString() ?? _newId());
        final payload = <String, Object?>{
          ...?existing,
          ...result,
          'id': id,
          'hotel_id': widget.hotelId,
          'restaurant_id': widget.restaurantId,
          'reservation_number': existing?['reservation_number'] ?? 'RES-${DateTime.now().millisecondsSinceEpoch}',
          'status': existing?['status'] ?? 'pending',
          'rooms_count': requestedRoomCount,
          'updated_at': DateTime.now().toUtc().toIso8601String(),
        };
        final writes = <HotelWorkspaceWrite>[
          (
            entityType: 'hotel_reservation',
            entityId: id,
            hotelId: widget.hotelId,
            payload: payload,
          ),
        ];
        final selectedAdditionalRoomIds = selectedRoomIds.skip(1).toSet();
        final nowUtc = DateTime.now().toUtc().toIso8601String();
        // Preserve allocation history: released rooms are updated as inactive
        // records and synchronized, never tombstoned or physically deleted.
        for (final prior in existingRoomAllocations) {
          final priorRoomId = prior['room_id']?.toString();
          if (priorRoomId == null ||
              priorRoomId.isEmpty ||
              selectedAdditionalRoomIds.contains(priorRoomId)) {
            continue;
          }
          final allocationId = prior['id']?.toString();
          if (allocationId == null || allocationId.isEmpty) continue;
          writes.add((
            entityType: 'hotel_room_allocation',
            entityId: allocationId,
            hotelId: widget.hotelId,
            payload: {
              ...prior,
              'id': allocationId,
              'hotel_id': widget.hotelId,
              'reservation_id': id,
              'is_active': false,
              'status': 'released',
              'released_at': nowUtc,
              'updated_at': nowUtc,
            },
          ));
        }
        for (final roomId in selectedAdditionalRoomIds) {
          final prior = existingRoomAllocations.where(
            (allocation) => allocation['room_id']?.toString() == roomId,
          );
          final allocationId = prior.isEmpty ? _newId() : prior.first['id'].toString();
          writes.add((
            entityType: 'hotel_room_allocation',
            entityId: allocationId,
            hotelId: widget.hotelId,
            payload: {
              if (prior.isNotEmpty) ...prior.first,
              'id': allocationId,
              'hotel_id': widget.hotelId,
              'reservation_id': id,
              'room_id': roomId,
              'check_in_date': _dateOnly(checkIn),
              'check_out_date': _dateOnly(checkOut),
              'is_active': true,
              'status': 'assigned',
              'updated_at': nowUtc,
            },
          ));
        }
        await _repository.saveMany(writes: writes);
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(content: Text('Reservation saved locally and queued for synchronization.')),
          );
          await _refresh();
        }
      } finally {
        requests.dispose();
        notes.dispose();
        packageAmount.dispose();
        discountAmount.dispose();
        taxRate.dispose();
        bookingReference.dispose();
      }
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Unable to save reservation: $error')),
        );
      }
    }
  }

  Future<void> _showRoomHistory(Map<String, Object?> room) async {
    final raw = room['status_history'];
    final history = raw is List ? raw.whereType<Map>().toList().reversed.toList() : <Map>[];
    if (!mounted) return;
    await showDialog<void>(context: context, builder: (dialogContext) => AlertDialog(
      title: Text('Room ${room['room_number'] ?? ''} history'),
      content: SizedBox(width: 420, child: history.isEmpty
        ? const Text('No status changes have been recorded yet.')
        : ListView(shrinkWrap: true, children: history.map((entry) => ListTile(
            leading: const Icon(Icons.history),
            title: Text((entry['status'] ?? 'Unknown').toString().replaceAll('_', ' ')),
            subtitle: Text('${entry['changed_at'] ?? ''} · Previous: ${entry['previous_status'] ?? '—'}'),
          )).toList())),
      actions: [TextButton(onPressed: () => Navigator.of(dialogContext).pop(), child: const Text('Close'))],
    ));
  }

  Future<void> _changeRoomStatus(Map<String, Object?> room, String status) async {
    final id = room['id']?.toString();
    if (id == null || id.isEmpty || !mounted) return;
    final current = room['operational_status']?.toString().toLowerCase();
    if (current == 'occupied' && status != 'maintenance' && status != 'blocked') {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Check out the guest before changing an occupied room status.')),
      );
      return;
    }
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Update room status'),
        content: Text('Change room ${room['room_number'] ?? '—'} to ${status.replaceAll('_', ' ')}?'),
        actions: [
          TextButton(onPressed: () => Navigator.of(dialogContext).pop(false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.of(dialogContext).pop(true), child: const Text('Update')),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    try {
      final now = DateTime.now().toUtc().toIso8601String();
      await _repository.save(
        entityType: 'hotel_room',
        entityId: id,
        hotelId: widget.hotelId,
        payload: {
          ...room,
          'id': id,
          'hotel_id': widget.hotelId,
          'operational_status': status,
          'status_history': [
            ...((room['status_history'] is List) ? List<Object?>.from(room['status_history'] as List) : const <Object?>[]),
            {'status': status, 'previous_status': current, 'changed_at': now, 'source': 'android'},
          ],
          if (status == 'cleaning') 'housekeeping_status': 'dirty',
          if (status == 'available') 'housekeeping_status': 'clean',
          'updated_at': now,
        },
      );
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Room status updated to ${status.replaceAll('_', ' ')} and queued for synchronization.')),
        );
        await _refresh();
      }
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Unable to update room status: $error')),
        );
      }
    }
  }

  Future<void> _changeHousekeepingStatus(Map<String, Object?> task, String targetStatus) async {
    const allowed = {'open': {'in_progress', 'cancelled'}, 'in_progress': {'completed', 'open', 'cancelled'}};
    final current = task['status']?.toString().toLowerCase() ?? 'open';
    if (!(allowed[current]?.contains(targetStatus) ?? false)) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Cannot change housekeeping task from $current to $targetStatus.')));
      return;
    }
    final id = task['id']?.toString();
    if (id == null || id.isEmpty) return;
    try {
      final now = DateTime.now().toUtc().toIso8601String();
      final writes = <HotelWorkspaceWrite>[(entityType: 'hotel_housekeeping_task', entityId: id, hotelId: widget.hotelId, payload: {...task, 'id': id, 'hotel_id': widget.hotelId, 'status': targetStatus, if (targetStatus == 'in_progress') 'started_at': now, if (targetStatus == 'completed') 'completed_at': now, 'updated_at': now})];
      final roomId = task['room_id']?.toString();
      if (targetStatus == 'completed' && roomId != null && roomId.isNotEmpty) {
        final room = await _repository.get(entityType: 'hotel_room', entityId: roomId, hotelId: widget.hotelId);
        if (room != null) {
          final operational = room['operational_status']?.toString().toLowerCase();
          writes.add((entityType: 'hotel_room', entityId: roomId, hotelId: widget.hotelId, payload: {...room, 'id': roomId, 'hotel_id': widget.hotelId, 'housekeeping_status': 'clean', if (operational == 'cleaning') 'operational_status': 'available', 'updated_at': now}));
        }
      }
      await _repository.saveMany(writes: writes);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(targetStatus == 'completed' ? 'Cleaning completed. Room readiness updated and queued for synchronization.' : 'Housekeeping task marked $targetStatus and queued for synchronization.')));
        await _refresh();
      }
    } catch (error) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Unable to update housekeeping task: $error')));
    }
  }

  Future<void> _changeReservationStatus(
    Map<String, Object?> reservation,
    String targetStatus,
  ) async {
    if (!mounted) return;
    final currentStatus = reservation['status']?.toString() ?? 'pending';
    final allowed = switch (currentStatus) {
      'pending' => const {'confirmed', 'cancelled', 'no_show'},
      'confirmed' => const {'checked_in', 'cancelled', 'no_show'},
      'checked_in' => const {'checked_out'},
      _ => const <String>{},
    };
    if (!allowed.contains(targetStatus)) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Cannot change reservation from $currentStatus to $targetStatus.')),
      );
      return;
    }
    final reasonController = TextEditingController();
    try {
      final result = await showDialog<String?>(
        context: context,
        builder: (dialogContext) => AlertDialog(
          title: Text(switch (targetStatus) {
            'confirmed' => 'Confirm reservation',
            'checked_in' => 'Check in guest',
            'checked_out' => 'Check out guest',
            'cancelled' => 'Cancel reservation',
            'no_show' => 'Mark guest as no-show',
            _ => 'Update reservation',
          }),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text('Reservation ${reservation['reservation_number'] ?? reservation['id']}'),
              if (targetStatus == 'checked_in' || targetStatus == 'checked_out')
                Text(targetStatus == 'checked_in'
                    ? 'The guest will be marked as checked in. The room assignment will remain active.'
                    : 'The guest will be checked out and active room allocations will be released.'),
              if (targetStatus == 'cancelled' || targetStatus == 'no_show') ...[
                const SizedBox(height: 12),
                TextField(
                  controller: reasonController,
                  maxLines: 2,
                  decoration: InputDecoration(
                    labelText: targetStatus == 'cancelled'
                        ? 'Cancellation reason'
                        : 'No-show notes',
                    border: const OutlineInputBorder(),
                  ),
                ),
              ],
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(),
              child: const Text('Keep reservation'),
            ),
            FilledButton(
              onPressed: () => Navigator.of(dialogContext).pop(reasonController.text.trim()),
              child: Text(switch (targetStatus) {
                'confirmed' => 'Confirm',
                'checked_in' => 'Check in',
                'checked_out' => 'Check out',
                _ => 'Continue',
              }),
            ),
          ],
        ),
      );
      if (result == null || !mounted) return;
      final reason = result.trim();
      if (targetStatus == 'cancelled' && reason.isEmpty) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Enter a cancellation reason before cancelling.')),
        );
        return;
      }
      final id = reservation['id']?.toString();
      if (id == null || id.isEmpty) return;
      final allocations = await _repository.listForHotel(
        entityType: 'hotel_room_allocation',
        hotelId: widget.hotelId,
      );
      if (!mounted) return;
      final activeAllocations = allocations.where((item) =>
        item['reservation_id']?.toString() == id &&
        item['is_active'] != false && item['is_active'] != 0,
      ).toList();
      if (targetStatus == 'checked_in' &&
          reservation['room_id'] == null && activeAllocations.isEmpty) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Assign at least one room before checking in this guest.')),
        );
        return;
      }
      final now = DateTime.now().toUtc().toIso8601String();
      final roomIds = <String>{
        if (reservation['room_id']?.toString().isNotEmpty == true)
          reservation['room_id'].toString(),
        ...activeAllocations.map((item) => item['room_id']?.toString() ?? '')
            .where((roomId) => roomId.isNotEmpty),
      };
      final writes = <HotelWorkspaceWrite>[
        (
          entityType: 'hotel_reservation',
          entityId: id,
          hotelId: widget.hotelId,
          payload: {
            ...reservation,
            'status': targetStatus,
            if (targetStatus == 'checked_in') 'checked_in_at': now,
            if (targetStatus == 'checked_out') 'checked_out_at': now,
            if (targetStatus == 'cancelled') 'cancellation_reason': reason,
            if (targetStatus == 'cancelled') 'cancelled_at': now,
            if (targetStatus == 'no_show' && reason.isNotEmpty)
              'internal_notes': [reservation['internal_notes'], 'No-show: $reason']
                  .where((value) => value != null && value.toString().trim().isNotEmpty)
                  .join('\n'),
            'updated_at': now,
          },
        ),
      ];
      if (targetStatus == 'checked_in' || targetStatus == 'checked_out' ||
          targetStatus == 'cancelled' || targetStatus == 'no_show') {
        for (final roomId in roomIds) {
          final room = await _repository.get(
            entityType: 'hotel_room',
            entityId: roomId,
            hotelId: widget.hotelId,
          );
          if (room == null) continue;
          final currentRoomStatus = room['operational_status']?.toString().toLowerCase();
          if (targetStatus == 'checked_in' || targetStatus == 'checked_out') {
            writes.add((
              entityType: 'hotel_room',
              entityId: roomId,
              hotelId: widget.hotelId,
              payload: {
                ...room,
                'id': roomId,
                'hotel_id': widget.hotelId,
                'operational_status': targetStatus == 'checked_in' ? 'occupied' : 'cleaning',
                if (targetStatus == 'checked_out') 'housekeeping_status': 'dirty',
                'updated_at': now,
              },
            ));
          } else if (currentRoomStatus == 'reserved') {
            writes.add((
              entityType: 'hotel_room',
              entityId: roomId,
              hotelId: widget.hotelId,
              payload: {
                ...room,
                'id': roomId,
                'hotel_id': widget.hotelId,
                'operational_status': 'available',
                'updated_at': now,
              },
            ));
          }
          if (targetStatus == 'checked_out') {
            final taskId = _newId();
            writes.add((
              entityType: 'hotel_housekeeping_task',
              entityId: taskId,
              hotelId: widget.hotelId,
              payload: {
                'id': taskId,
                'hotel_id': widget.hotelId,
                'room_id': roomId,
                'task_type': 'turnover',
                'status': 'open',
                'priority': 'high',
                'title': 'Guest checkout room turnover',
                'notes': 'Automatically created after checkout of reservation ${reservation['reservation_number'] ?? id}.',
                'created_at': now,
                'updated_at': now,
              },
            ));
          }
        }
      }
      if (targetStatus == 'cancelled' || targetStatus == 'no_show' ||
          targetStatus == 'checked_out') {
        for (final allocation in activeAllocations) {
          final allocationId = allocation['id']?.toString();
          if (allocationId == null || allocationId.isEmpty) continue;
          writes.add((
            entityType: 'hotel_room_allocation',
            entityId: allocationId,
            hotelId: widget.hotelId,
            payload: {
              ...allocation,
              'is_active': false,
              'status': 'released',
              'released_at': now,
              'updated_at': now,
            },
          ));
        }
      }
      await _repository.saveMany(writes: writes);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(switch (targetStatus) {
            'checked_in' => 'Guest checked in. Room assignment saved and queued for synchronization.',
            'checked_out' => 'Guest checked out. Active room allocations released and queued for synchronization.',
            _ => 'Reservation marked $targetStatus and queued for synchronization.',
          })),
        );
        await _refresh();
      }
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Unable to update reservation status: $error')),
        );
      }
    } finally {
      reasonController.dispose();
    }
  }

  Future<void> _generateGuestPortalCredentials(
    Map<String, Object?> reservation,
  ) async {
    final reservationId = reservation['id']?.toString();
    if (reservationId == null || reservationId.isEmpty || !mounted) return;
    final property = await _repository.get(
      entityType: 'hotel_property',
      entityId: widget.hotelId,
      hotelId: widget.hotelId,
    );
    if (!mounted) return;
    final rawSettings = property?['settings'];
    final settings = <String, Object?>{
      if (rawSettings is Map) ...Map<String, Object?>.from(rawSettings),
      if (rawSettings is String && rawSettings.trim().isNotEmpty)
        ...(() {
          try {
            final decoded = jsonDecode(rawSettings);
            return decoded is Map ? Map<String, Object?>.from(decoded) : <String, Object?>{};
          } catch (_) {
            return <String, Object?>{};
          }
        })(),
    };
    final rawPreferences = settings['guest_portal_delivery_preferences'];
    final savedPreferences = rawPreferences is Map
        ? Map<String, Object?>.from(rawPreferences)
        : <String, Object?>{};
    var sendEmail = savedPreferences['email'] != false;
    var sendSms = savedPreferences['sms'] == true;
    final preferences = await showDialog<Map<String, bool>>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (context, setDialogState) => AlertDialog(
          title: const Text('Guest portal credentials'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text('Generate a private access code and choose how reception should deliver it.'),
              const SizedBox(height: 12),
              CheckboxListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('Send by email'),
                value: sendEmail,
                onChanged: (value) => setDialogState(() => sendEmail = value ?? false),
              ),
              CheckboxListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('Send by SMS'),
                value: sendSms,
                onChanged: (value) => setDialogState(() => sendSms = value ?? false),
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () => Navigator.of(dialogContext).pop({
                'send_email': sendEmail,
                'send_sms': sendSms,
              }),
              child: const Text('Generate credentials'),
            ),
          ],
        ),
      ),
    );
    if (preferences == null || !mounted) return;

    if (property != null) {
      try {
        await _repository.save(
          entityType: 'hotel_property',
          entityId: widget.hotelId,
          hotelId: widget.hotelId,
          payload: {
            ...property,
            'id': widget.hotelId,
            'hotel_id': widget.hotelId,
            'restaurant_id': widget.restaurantId,
            'settings': {
              ...settings,
              'guest_portal_delivery_preferences': {
                'email': preferences['send_email'] == true,
                'sms': preferences['send_sms'] == true,
              },
            },
            'updated_at': DateTime.now().toUtc().toIso8601String(),
          },
        );
      } catch (error) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text('Preferences could not be saved locally: $error')),
          );
        }
      }
    }

    try {
      final raw = await sb.Supabase.instance.client.rpc(
        'hotel_guest_portal_staff_credentials',
        params: {'p_reservation_id': reservationId},
      );
      if (raw is! Map) {
        throw const FormatException('Credential service returned an invalid response.');
      }
      final credentials = Map<String, dynamic>.from(raw);
      final bookingReference = credentials['booking_reference']?.toString() ?? '';
      final accessCode = credentials['access_code']?.toString() ?? '';
      final propertySlug = credentials['property_slug']?.toString() ?? '';
      if (bookingReference.isEmpty || accessCode.isEmpty) {
        throw const FormatException('Credential service did not return the booking reference and access code.');
      }

      String deliveryStatus = 'Manual delivery selected.';
      if (preferences['send_email'] == true || preferences['send_sms'] == true) {
        try {
          final deliveryResult = await sb.Supabase.instance.client.functions.invoke(
            'hotel-guest-credentials',
            body: {
              'property': propertySlug,
              'booking_reference': bookingReference,
              'access_code': accessCode,
              'send_email': preferences['send_email'] == true,
              'send_sms': preferences['send_sms'] == true,
            },
          );
          final data = deliveryResult.data;
          final delivery = data is Map && data['delivery'] is Map
              ? Map<String, dynamic>.from(data['delivery'] as Map)
              : <String, dynamic>{};
          deliveryStatus = [
            if (preferences['send_email'] == true) "Email: ${delivery['email'] ?? 'unknown'}",
            if (preferences['send_sms'] == true) "SMS: ${delivery['sms'] ?? 'unknown'}",
          ].join(' · ');
        } catch (error) {
          deliveryStatus = 'Automatic delivery failed: $error. Use the credentials below for manual delivery.';
        }
      }

      if (!mounted) return;
      final portalUrl = propertySlug.isEmpty
          ? 'Guest portal is not configured for this property.'
          : 'https://funtastikpos.co.in/hotel-guest-portal.html?property=$propertySlug';
      await showDialog<void>(
        context: context,
        builder: (dialogContext) => AlertDialog(
          title: const Text('Guest portal credentials generated'),
          content: SelectableText(
            'Booking reference: $bookingReference\n'
            'Private access code: $accessCode\n'
            'Portal: $portalUrl\n\n'
            '$deliveryStatus',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(),
              child: const Text('Close'),
            ),
          ],
        ),
      );
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Unable to generate guest portal credentials: $error')),
        );
      }
    }
  }

  Future<void> _edit([Map<String, Object?>? existing]) async {
    if (widget.entityType == 'hotel_property' && existing == null) {
      try {
        final remote = await sb.Supabase.instance.client.from('hotel_properties')
          .select('*').eq('id', widget.hotelId).maybeSingle();
        if (remote != null) existing = Map<String, Object?>.from(remote);
      } catch (_) {
        // Existing local profile remains editable when the device is offline.
      }
    }
    if (widget.entityType == 'hotel_reservation') {
      await _editReservation(existing);
      return;
    }
    if (!mounted) return;
    final fields = _fields[widget.entityType] ?? ['name', 'description', 'status'];
    final referenceTypes = <String, String>{
      'building_id': 'hotel_building',
      'floor_id': 'hotel_floor',
      'room_type_id': 'hotel_room_type',
    };
    final references = <String, List<Map<String, Object?>>>{};
    for (final entry in referenceTypes.entries) {
      if (fields.contains(entry.key)) {
        references[entry.key] = await _repository.listForHotel(entityType: entry.value, hotelId: widget.hotelId);
      }
    }
    if (!mounted) return;
    final selections = <String, String?>{
      for (final key in referenceTypes.keys)
        if (fields.contains(key)) key: existing?[key]?.toString(),
    };
    const choiceOptions = <String, List<String>>{
      'operational_status': ['available', 'reserved', 'occupied', 'cleaning', 'maintenance', 'blocked'],
      'housekeeping_status': ['clean', 'dirty', 'inspected', 'in_progress', 'out_of_order'],
      'category': ['room', 'bathroom', 'property', 'accessibility'],
      'rate_plan': ['standard', 'non_refundable', 'corporate', 'seasonal', 'custom'],
      'tariff_basis': ['per_night', 'per_day', 'per_hour'],
      'tax_inclusive': ['true', 'false'],
      'gender': ['female', 'male', 'non_binary', 'prefer_not_to_say'],
    };
    final choiceSelections = <String, String?>{
      for (final key in choiceOptions.keys)
        if (fields.contains(key)) key: existing?[key]?.toString() ?? (key == 'tax_inclusive' ? 'false' : choiceOptions[key]!.first),
    };
    final controllers = <String, TextEditingController>{
      for (final field in fields)
        field: TextEditingController(text: existing?[field]?.toString() ?? const {
          'floor_number': '0', 'sort_order': '0', 'max_adults': '2',
          'max_children': '0', 'base_occupancy': '2', 'capacity': '2',
          'layout_x': '0', 'layout_y': '0', 'layout_width': '112',
          'layout_height': '76', 'layout_rotation': '0', 'tariff_paise': '0',
        }[field] ?? ''),
    };

    try {
      // A dismissed or cancelled dialog is a normal outcome. Do not attempt
      // persistence unless the user explicitly confirms Save locally.
      final accepted = await showDialog<bool>(
        context: context,
        barrierDismissible: true,
        builder: (dialogContext) => AlertDialog(
          title: Text(existing == null ? 'Add ${widget.title}' : 'Edit ${widget.title}'),
          content: SizedBox(
            width: 480,
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  for (final field in fields)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 10),
                      child: choiceOptions.containsKey(field)
                        ? DropdownButtonFormField<String>(
                            initialValue: choiceOptions[field]!.contains(choiceSelections[field]) ? choiceSelections[field] : choiceOptions[field]!.first,
                            isExpanded: true,
                            decoration: InputDecoration(labelText: field.replaceAll('_', ' '), border: const OutlineInputBorder()),
                            items: choiceOptions[field]!.map((value) => DropdownMenuItem(value: value, child: Text(value.replaceAll('_', ' ')))).toList(),
                            onChanged: (value) => choiceSelections[field] = value,
                          )
                        : referenceTypes.containsKey(field)
                        ? DropdownButtonFormField<String>(
                            initialValue: references[field]!.any((r) => r['id']?.toString() == selections[field]) ? selections[field] : null,
                            isExpanded: true,
                            decoration: InputDecoration(labelText: field.replaceAll('_', ' '), border: const OutlineInputBorder()),
                            items: references[field]!.map((r) => DropdownMenuItem<String>(
                              value: r['id']?.toString(),
                              child: Text((r['name'] ?? r['room_number'] ?? 'Unnamed').toString(), overflow: TextOverflow.ellipsis),
                            )).where((item) => item.value != null).toList(),
                            onChanged: (value) => selections[field] = value,
                          )
                        : TextField(
                            controller: controllers[field]!,
                            keyboardType: const {'floor_number','sort_order','capacity','max_adults','max_children','base_occupancy','size_sqft','layout_x','layout_y','layout_width','layout_height','layout_rotation','tariff_paise','base_rate','extra_adult_rate','extra_child_rate'}.contains(field)
                              ? const TextInputType.numberWithOptions(decimal: true) : TextInputType.text,
                            maxLines: const {'description','notes','amenities','image_urls','settings','invoice_footer'}.contains(field) ? 3 : 1,
                            decoration: InputDecoration(labelText: field.replaceAll('_', ' '),
                              helperText: field == 'image_urls' ? 'Enter image URLs as a JSON array.' : field == 'amenities' ? 'Enter amenity names as a JSON array.' : null,
                              border: const OutlineInputBorder()),
                          ),
                    ),
                ],
              ),
            ),
          ),
          actions: [
            TextButton(
              // Explicitly return false; Cancel must never be interpreted as
              // a save, delete, or implicit dismissal.
              onPressed: () => Navigator.of(dialogContext).pop(false),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () {
                final required = _requiredFields[widget.entityType] ?? const <String>[];
                final missing = required.where((field) {
                  if (referenceTypes.containsKey(field)) {
                    return selections[field] == null || selections[field]!.isEmpty;
                  }
                  if (choiceOptions.containsKey(field)) {
                    return choiceSelections[field] == null || choiceSelections[field]!.isEmpty;
                  }
                  return controllers[field]?.text.trim().isEmpty ?? true;
                }).toList();
                if (missing.isNotEmpty) {
                  ScaffoldMessenger.of(dialogContext).showSnackBar(
                    SnackBar(
                      content: Text(
                        'Complete required fields: ${missing.map((field) => field.replaceAll('_', ' ')).join(', ')}',
                      ),
                    ),
                  );
                  return;
                }
                Navigator.of(dialogContext).pop(true);
              },
              child: const Text('Save locally'),
            ),
          ],
        ),
      );

      if (accepted != true || !mounted) return;

      final id = widget.entityType == 'hotel_property' ? widget.hotelId : (existing?['id']?.toString() ?? _newId());
      final payload = <String, Object?>{
        ...?existing,
        'id': id,
        'hotel_id': widget.hotelId,
        'restaurant_id': widget.restaurantId,
        'updated_at': DateTime.now().toUtc().toIso8601String(),
        for (final entry in controllers.entries)
          if (entry.value.text.trim().isNotEmpty)
            entry.key: const {'amenities', 'image_urls', 'settings', 'days_of_week'}.contains(entry.key)
              ? jsonDecode(entry.value.text.trim())
              : entry.value.text.trim(),
        for (final entry in selections.entries)
          if (entry.value != null && entry.value!.isNotEmpty) entry.key: entry.value,
        for (final entry in choiceSelections.entries)
          if (entry.value != null) entry.key: entry.key == 'tax_inclusive' ? entry.value == 'true' : entry.value,
      };

      if (widget.entityType == 'hotel_guest') {
        final candidates = await _repository.listForHotel(entityType: 'hotel_guest', hotelId: widget.hotelId);
        final phone = (payload['phone'] ?? '').toString().replaceAll(RegExp(r'[^0-9]'), '');
        final email = (payload['email'] ?? '').toString().trim().toLowerCase();
        final duplicates = candidates.where((guest) {
          if (guest['id']?.toString() == id) return false;
          if (guest['archived_at'] != null || guest['merged_into_guest_id'] != null) return false;
          final existingPhone = (guest['phone'] ?? '').toString().replaceAll(RegExp(r'[^0-9]'), '');
          final existingEmail = (guest['email'] ?? '').toString().trim().toLowerCase();
          return (phone.length >= 7 && phone == existingPhone) || (email.isNotEmpty && email == existingEmail);
        }).toList();
        if (duplicates.isNotEmpty) {
          if (!mounted) return;
          final proceed = await showDialog<bool>(context: context, builder: (dialogContext) => AlertDialog(
            title: const Text('Possible duplicate guest'),
            content: Text('A guest with matching phone or email already exists: ${duplicates.map((g) => g['full_name'] ?? 'Unnamed').join(', ')}. Review the existing profile before creating another one.'),
            actions: [TextButton(onPressed: () => Navigator.pop(dialogContext, false), child: const Text('Cancel')),
              FilledButton(onPressed: () => Navigator.pop(dialogContext, true), child: const Text('Create separate profile'))],
          ));
          if (proceed != true) return;
        }
      }
      await _repository.save(
        entityType: widget.entityType,
        entityId: id,
        hotelId: widget.hotelId,
        payload: payload,
      );
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Saved on this device and queued for synchronization.')),
        );
        await _refresh();
      }
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Unable to complete hotel editor: $error')),
        );
      }
    } finally {
      // The dialog is gone before controllers are disposed, and every exit
      // path (Save, Cancel, barrier dismissal, or exception) disposes once.
      for (final controller in controllers.values) {
        controller.dispose();
      }
    }
  }


  Future<void> _showGuestStayHistory(Map<String, Object?> guest) async {
    final guestId = guest['id']?.toString();
    if (guestId == null) return;
    try {
      final reservations = await _repository.listForHotel(entityType: 'hotel_reservation', hotelId: widget.hotelId);
      final rooms = await _repository.listForHotel(entityType: 'hotel_room', hotelId: widget.hotelId);
      final roomById = {for (final room in rooms) room['id']?.toString(): room};
      final stays = reservations.where((r) =>
        (r['guest_id'] ?? r['primary_guest_id'])?.toString() == guestId).toList()
        ..sort((a,b) => (b['check_in_date'] ?? '').toString().compareTo((a['check_in_date'] ?? '').toString()));
      if (!mounted) return;
      await showDialog<void>(context: context, builder: (dialogContext) => AlertDialog(
        title: Text('Stay history · ${guest['full_name'] ?? 'Guest'}'),
        content: SizedBox(width: 560, child: SingleChildScrollView(child: Column(
          mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start,
          children: stays.isEmpty ? [const Text('No reservation or stay history is available on this device yet.')] : [
            for (final stay in stays) Builder(builder: (context) {
              final room = roomById[stay['room_id']?.toString()];
              return ListTile(contentPadding: EdgeInsets.zero,
                title: Text('Room ${room?['room_number'] ?? '—'} · ${stay['status'] ?? 'Unknown'}'),
                subtitle: Text('${stay['check_in_date'] ?? '—'} → ${stay['check_out_date'] ?? '—'}\\nBooking ${stay['booking_reference'] ?? stay['reservation_number'] ?? '—'}'));
            }),
          ],
        ))),
        actions: [TextButton(onPressed: () => Navigator.pop(dialogContext), child: const Text('Close'))],
      ));
    } catch (error) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Unable to load guest history: $error')));
    }
  }

  Future<void> _mergeGuest(Map<String, Object?> source) async {
    final sourceId = source['id']?.toString();
    if (sourceId == null) return;
    final guests = await _repository.listForHotel(entityType: 'hotel_guest', hotelId: widget.hotelId);
    final candidates = guests.where((g) => g['id']?.toString() != sourceId &&
      (g['archived_at'] == null || g['archived_at'].toString().isEmpty) &&
      (g['merged_into_guest_id'] == null || g['merged_into_guest_id'].toString().isEmpty)).toList();
    if (candidates.isEmpty) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('No active profile is available to keep.')));
      return;
    }
    String? targetId;
    final reason = TextEditingController();
    if (!mounted) { reason.dispose(); return; }
    final accepted = await showDialog<bool>(context: context, builder: (dialogContext) => StatefulBuilder(
      builder: (context, setDialogState) => AlertDialog(
        title: const Text('Merge duplicate guest'),
        content: SizedBox(width: 480, child: Column(mainAxisSize: MainAxisSize.min, children: [
          Text('Merge ${source['full_name'] ?? 'this profile'} into the surviving guest profile.'),
          const SizedBox(height: 12),
          DropdownButtonFormField<String>(isExpanded: true, initialValue: targetId,
            decoration: const InputDecoration(labelText: 'Keep this guest', border: OutlineInputBorder()),
            items: candidates.map((g) => DropdownMenuItem(value: g['id']?.toString(), child: Text(g['full_name']?.toString() ?? 'Guest'))).toList(),
            onChanged: (v) => setDialogState(() => targetId = v)),
          const SizedBox(height: 12),
          TextField(controller: reason, maxLength: 1000, maxLines: 3,
            decoration: const InputDecoration(labelText: 'Reason (minimum 8 characters)', border: OutlineInputBorder())),
        ])),
        actions: [TextButton(onPressed: () => Navigator.pop(dialogContext, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(dialogContext, targetId != null && reason.text.trim().length >= 8),
            child: const Text('Merge profiles'))],
      ),
    ));
    if (accepted != true || targetId == null) { reason.dispose(); return; }
    try {
      await sb.Supabase.instance.client.rpc('hotel_merge_guest_profiles', params: {
        'p_source_guest_id': sourceId, 'p_target_guest_id': targetId, 'p_reason': reason.text.trim(),
      });
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Guest profiles merged in the hotel database. Refresh sync to update this device.')));
      await _refresh();
    } catch (error) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Unable to merge guest profiles: $error')));
    } finally { reason.dispose(); }
  }

  Future<void> _exportGuests() async {
    final guests = await _repository.listForHotel(entityType: 'hotel_guest', hotelId: widget.hotelId);
    final filtered = guests.where((g) {
      final archived = g['archived_at'] != null && g['archived_at'].toString().isNotEmpty;
      if (archived != _showArchivedGuests) return false;
      final term = _guestSearchController.text.trim().toLowerCase();
      return term.isEmpty || ['full_name','email','phone','nationality','company_name','city']
        .any((key) => (g[key] ?? '').toString().toLowerCase().contains(term));
    }).toList();
    const columns = ['full_name','phone','email','address','city','state','country','date_of_birth','nationality','preferred_language','company_name','emergency_contact_name','emergency_contact_phone','accessibility_notes','notes'];
    String csvCell(Object? value) => '"${(value ?? '').toString().replaceAll('"', '""')}"';
    final csv = ([columns.join(',')] + filtered.map((g) => columns.map((key) => csvCell(g[key])).join(',')).toList()).join('\n');
    await Clipboard.setData(ClipboardData(text: csv));
    if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Exported ${filtered.length} guest profiles to clipboard (identity document references excluded).')));
  }

  Future<void> _archiveGuest(Map<String, Object?> record) async {
    final id = record['id']?.toString();
    if (id == null || id.isEmpty) return;
    final confirmed = await showDialog<bool>(context: context, builder: (dialogContext) => AlertDialog(
      title: const Text('Archive guest profile?'),
      content: const Text('The guest will be hidden from the active directory. Reservation and stay history will be retained.'),
      actions: [TextButton(onPressed: () => Navigator.pop(dialogContext, false), child: const Text('Cancel')),
        FilledButton(onPressed: () => Navigator.pop(dialogContext, true), child: const Text('Archive'))],
    ));
    if (confirmed != true) return;
    try {
      await _repository.save(entityType: 'hotel_guest', entityId: id, hotelId: widget.hotelId,
        payload: {...record, 'id': id, 'hotel_id': widget.hotelId,
          'archived_at': DateTime.now().toUtc().toIso8601String(),
          'archived_by': sb.Supabase.instance.client.auth.currentUser?.id,
          'updated_at': DateTime.now().toUtc().toIso8601String()});
      await _refresh();
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Guest archived and queued for synchronization.')));
    } catch (error) { if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Unable to archive guest: $error'))); }
  }

  Future<void> _restoreGuest(Map<String, Object?> record) async {
    final id = record['id']?.toString();
    if (id == null || id.isEmpty) return;
    try {
      await _repository.save(entityType: 'hotel_guest', entityId: id, hotelId: widget.hotelId,
        payload: {...record, 'id': id, 'hotel_id': widget.hotelId, 'archived_at': null, 'archived_by': null,
          'updated_at': DateTime.now().toUtc().toIso8601String()});
      await _refresh();
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Guest restored and queued for synchronization.')));
    } catch (error) { if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Unable to restore guest: $error'))); }
  }

  Future<void> _deactivate(Map<String, Object?> record) async {
    final id = record['id']?.toString();
    if (id == null) return;
    try {
      await _repository.deactivate(
        entityType: widget.entityType,
        entityId: id,
        hotelId: widget.hotelId,
      );
      await _refresh();
    } catch (error) {
      if (mounted) { ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Unable to deactivate: $error')),
      ); }
    }
  }

  List<Object?> _jsonList(Object? value) {
    if (value is List) return value.cast<Object?>();
    if (value is String && value.trim().isNotEmpty) {
      try {
        final decoded = jsonDecode(value);
        if (decoded is List) return decoded.cast<Object?>();
      } catch (_) { return const []; }
    }
    return const [];
  }

  String _label(Map<String, Object?> record) {
    for (final key in ['room_number', 'full_name', 'name', 'title', 'description', 'id']) {
      final value = record[key]?.toString();
      if (value != null && value.isNotEmpty) return value;
    }
    return 'Hotel record';
  }

  Future<void> _saveLayoutPosition(Map<String, Object?> room, Offset position) async {
    final id = room['id']?.toString();
    if (id == null || id.isEmpty) return;
    await _repository.save(entityType: 'hotel_room', entityId: id, hotelId: widget.hotelId,
      payload: {...room, 'id': id, 'hotel_id': widget.hotelId, 'layout_x': position.dx.roundToDouble(),
        'layout_y': position.dy.roundToDouble(), 'updated_at': DateTime.now().toUtc().toIso8601String()});
  }

  Widget _reservationCalendar(List<Map<String, Object?>> reservations) {
    final firstDay = DateTime(_reservationMonth.year, _reservationMonth.month, 1);
    final daysInMonth = DateTime(_reservationMonth.year, _reservationMonth.month + 1, 0).day;
    final leadingDays = firstDay.weekday % 7;
    final cells = <Widget>[
      for (final label in const ['S', 'M', 'T', 'W', 'T', 'F', 'S'])
        Center(child: Text(label, style: const TextStyle(fontWeight: FontWeight.bold))),
      for (var index = 0; index < leadingDays; index++) const SizedBox(height: 42),
      for (var day = 1; day <= daysInMonth; day++)
        Builder(builder: (context) {
          final date = DateTime(_reservationMonth.year, _reservationMonth.month, day);
          final count = reservations.where((reservation) {
            final start = DateTime.tryParse(reservation['check_in_date']?.toString() ?? '');
            final end = DateTime.tryParse(reservation['check_out_date']?.toString() ?? '');
            if (start == null || end == null) {
              return false;
            }
            final dayStart = DateTime(date.year, date.month, date.day);
            return !dayStart.isBefore(DateTime(start.year, start.month, start.day)) &&
                dayStart.isBefore(DateTime(end.year, end.month, end.day));
          }).length;
          final selected = _selectedReservationDate != null &&
              _selectedReservationDate!.year == date.year &&
              _selectedReservationDate!.month == date.month &&
              _selectedReservationDate!.day == date.day;
          return InkWell(
            borderRadius: BorderRadius.circular(9),
            onTap: () => setState(() => _selectedReservationDate = date),
            child: Container(
              height: 42,
              margin: const EdgeInsets.all(2),
              decoration: BoxDecoration(
                color: selected ? const Color(0xffe6dcfb) : Colors.transparent,
                border: Border.all(color: selected ? const Color(0xff9c83ca) : const Color(0xffe5e7eb)),
                borderRadius: BorderRadius.circular(9),
              ),
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Text('$day', style: TextStyle(fontWeight: selected ? FontWeight.bold : FontWeight.normal)),
                  if (count > 0)
                    Text('$count booking${count == 1 ? '' : 's'}',
                      style: const TextStyle(fontSize: 9, color: Color(0xff67518d))),
                ],
              ),
            ),
          );
        }),
    ];
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(10),
        child: Column(
          children: [
            Row(
              children: [
                IconButton(
                  tooltip: 'Previous month',
                  onPressed: () => setState(() {
                    _reservationMonth = DateTime(_reservationMonth.year, _reservationMonth.month - 1, 1);
                  }),
                  icon: const Icon(Icons.chevron_left),
                ),
                Expanded(
                  child: Text(
                    _reservationMonth.toString().substring(0, 7),
                    textAlign: TextAlign.center,
                    style: const TextStyle(fontWeight: FontWeight.bold),
                  ),
                ),
                IconButton(
                  tooltip: 'Next month',
                  onPressed: () => setState(() {
                    _reservationMonth = DateTime(_reservationMonth.year, _reservationMonth.month + 1, 1);
                  }),
                  icon: const Icon(Icons.chevron_right),
                ),
                TextButton(
                  onPressed: () => setState(() => _selectedReservationDate = null),
                  child: const Text('All dates'),
                ),
              ],
            ),
            GridView.count(
              crossAxisCount: 7,
              shrinkWrap: true,
              physics: const NeverScrollableScrollPhysics(),
              children: cells,
            ),
          ],
        ),
      ),
    );
  }

  Widget _floorLayout(List<Map<String, Object?>> rooms) {
    final active = rooms.where((r) => r['is_active'] != false && r['is_active'] != 0).toList();
    return Padding(padding: const EdgeInsets.all(12), child: Column(
      crossAxisAlignment: CrossAxisAlignment.start, children: [
        const Text('Floor layout', style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold)),
        const Text('Drag rooms to place them. Long-press a room to rotate it.'),
        const SizedBox(height: 12),
        Expanded(child: Container(
          decoration: BoxDecoration(color: const Color(0xfff3efff), borderRadius: BorderRadius.circular(14),
            border: Border.all(color: const Color(0xffd8c9f4))),
          child: LayoutBuilder(builder: (context, constraints) => Stack(children: [
            for (var index = 0; index < active.length; index++)
              Builder(builder: (context) {
                final room = active[index];
                final id = room['id']?.toString() ?? '$index';
                final savedX = (room['layout_x'] as num?)?.toDouble();
                final savedY = (room['layout_y'] as num?)?.toDouble();
                final position = _layoutPositions[id] ?? Offset(savedX ?? (24 + (index % 3) * 122).toDouble(),
                  savedY ?? (24 + (index ~/ 3) * 92).toDouble());
                return Positioned(left: position.dx.clamp(0, (constraints.maxWidth - 112).clamp(0, double.infinity)).toDouble(),
                  top: position.dy.clamp(0, (constraints.maxHeight - 76).clamp(0, double.infinity)).toDouble(),
                  child: GestureDetector(
                    onPanUpdate: (details) => setState(() => _layoutPositions[id] = (_layoutPositions[id] ?? position) + details.delta),
                    onPanEnd: (_) => _saveLayoutPosition(room, _layoutPositions[id] ?? position),
                    onLongPress: () async {
                      final rotation = (room['layout_rotation'] as num?)?.toInt() ?? 0;
                      await _repository.save(entityType: 'hotel_room', entityId: id, hotelId: widget.hotelId,
                        payload: {...room, 'id': id, 'hotel_id': widget.hotelId, 'layout_rotation': (rotation + 90) % 360,
                          'updated_at': DateTime.now().toUtc().toIso8601String()});
                      await _refresh();
                    },
                    child: Transform.rotate(angle: ((room['layout_rotation'] as num?)?.toDouble() ?? 0) * 3.1415926535 / 180,
                      child: Container(width: 104, height: 68, padding: const EdgeInsets.all(8),
                        decoration: BoxDecoration(color: const Color(0xffe6dcfb), border: Border.all(color: const Color(0xff9c83ca), width: 1.4),
                          borderRadius: BorderRadius.circular(10), boxShadow: const [BoxShadow(color: Color(0x22000000), blurRadius: 5)]),
                        child: Column(mainAxisAlignment: MainAxisAlignment.center, children: [
                          Text('Room ${room['room_number'] ?? ''}', style: const TextStyle(color: Color(0xff30234b), fontWeight: FontWeight.w800)),
                          Text((room['operational_status'] ?? 'available').toString(), style: const TextStyle(color: Color(0xff51416e), fontSize: 11)),
                        ]),
                      ),
                    ),
                  ),
                );
              }),
          ])),
        )),
      ],
    ));
  }

  @override
  void dispose() { _guestSearchController.dispose(); super.dispose(); }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: Text(widget.title), actions: [
      if (widget.entityType == 'hotel_guest') IconButton(tooltip: 'Export guest data (CSV)', icon: const Icon(Icons.file_download_outlined), onPressed: _exportGuests),
      if (widget.entityType == 'hotel_room')
        IconButton(tooltip: _showFloorLayout ? 'Show room list' : 'Open floor layout',
          icon: Icon(_showFloorLayout ? Icons.list_alt : Icons.grid_view),
          onPressed: () => setState(() => _showFloorLayout = !_showFloorLayout)),
    ]),
    floatingActionButton: FloatingActionButton.extended(
      onPressed: () => _edit(),
      icon: const Icon(Icons.add),
      label: const Text('Add'),
    ),
    body: FutureBuilder<List<Map<String, Object?>>>(
      future: _records,
      builder: (context, snapshot) {
        if (snapshot.connectionState != ConnectionState.done) {
          return const Center(child: CircularProgressIndicator());
        }
        if (snapshot.hasError) {
          return Center(child: Text('Unable to load local records: ${snapshot.error}'));
        }
        final rows = snapshot.data ?? const [];
        if (_showFloorLayout && widget.entityType == 'hotel_room') return _floorLayout(rows);
        if (rows.isEmpty && widget.entityType != 'hotel_reservation') {
          return Center(
            child: Column(mainAxisSize: MainAxisSize.min, children: [
            const Icon(Icons.hotel_outlined, size: 48),
            const SizedBox(height: 12),
            Text('No local ${widget.title.toLowerCase()} yet.'),
            const SizedBox(height: 8),
              FilledButton.icon(onPressed: () => _edit(), icon: const Icon(Icons.add), label: const Text('Create first record')),
            ]),
          );
        }
        final isReservationWorkspace = widget.entityType == 'hotel_reservation';
        final isGuestWorkspace = widget.entityType == 'hotel_guest';
        final visibleRows = rows.where((row) {
          if (isGuestWorkspace) {
            final archived = row['archived_at'] != null && row['archived_at'].toString().isNotEmpty;
            if (archived != _showArchivedGuests) return false;
            final term = _guestSearchController.text.trim().toLowerCase();
            if (term.isNotEmpty && !['full_name','email','phone','nationality','company_name','city']
                .any((key) => (row[key] ?? '').toString().toLowerCase().contains(term))) {
              return false;
            }
          }
          if (isReservationWorkspace && _reservationStatusFilter.isNotEmpty &&
              row['status']?.toString() != _reservationStatusFilter) {
            return false;
          }
          final selectedDate = _selectedReservationDate;
          if (isReservationWorkspace && selectedDate != null) {
            final start = DateTime.tryParse(row['check_in_date']?.toString() ?? '');
            final end = DateTime.tryParse(row['check_out_date']?.toString() ?? '');
            if (start == null || end == null) return false;
            final day = DateTime(selectedDate.year, selectedDate.month, selectedDate.day);
            if (day.isBefore(DateTime(start.year, start.month, start.day)) ||
                !day.isBefore(DateTime(end.year, end.month, end.day))) {
              return false;
            }
          }
          return true;
        }).toList();
        if (isGuestWorkspace) {
          visibleRows.sort((a, b) {
            if (_guestSortOrder == 'newest') return (b['created_at'] ?? '').toString().compareTo((a['created_at'] ?? '').toString());
            if (_guestSortOrder == 'last_stay') return (b['last_stay_at'] ?? '').toString().compareTo((a['last_stay_at'] ?? '').toString());
            return (a['full_name'] ?? '').toString().toLowerCase().compareTo((b['full_name'] ?? '').toString().toLowerCase());
          });
        }
        final reservationHeaderRows = isReservationWorkspace ? 2 : 0;
        final guestHeaderRows = isGuestWorkspace ? 1 : 0;
        return RefreshIndicator(
          onRefresh: _refresh,
          child: ListView.builder(
            padding: const EdgeInsets.fromLTRB(12, 12, 12, 88),
            itemCount: visibleRows.length + reservationHeaderRows + guestHeaderRows,
            itemBuilder: (context, index) {
              if (isGuestWorkspace && index == 0) {
                return Padding(padding: const EdgeInsets.fromLTRB(4, 4, 4, 12), child: Column(children: [
                  TextField(controller: _guestSearchController, onChanged: (_) => setState(() {}),
                    decoration: const InputDecoration(prefixIcon: Icon(Icons.search), labelText: 'Search guests by name, phone, email, nationality or company', border: OutlineInputBorder())),
                  const SizedBox(height: 8),
                  Row(children: [
                    Expanded(child: DropdownButtonFormField<String>(initialValue: _guestSortOrder,
                      decoration: const InputDecoration(labelText: 'Sort guests', border: OutlineInputBorder()),
                      items: const [DropdownMenuItem(value: 'name', child: Text('Name A–Z')), DropdownMenuItem(value: 'newest', child: Text('Recently added')), DropdownMenuItem(value: 'last_stay', child: Text('Most recent stay'))],
                      onChanged: (value) => setState(() => _guestSortOrder = value ?? 'name'))),
                    const SizedBox(width: 8),
                    FilterChip(label: Text(_showArchivedGuests ? 'Archived' : 'Active'), selected: _showArchivedGuests,
                      onSelected: (value) => setState(() => _showArchivedGuests = value)),
                  ]),
                ]));
              }
              if (isReservationWorkspace && index == 0) {
                return _reservationCalendar(rows);
              }
              if (isReservationWorkspace && index == 1) {
                return Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 8),
                  child: DropdownButtonFormField<String>(
                    initialValue: _reservationStatusFilter,
                    decoration: const InputDecoration(labelText: 'Reservation status', border: OutlineInputBorder()),
                    items: const [
                      DropdownMenuItem(value: '', child: Text('All statuses')),
                      DropdownMenuItem(value: 'pending', child: Text('Pending')),
                      DropdownMenuItem(value: 'confirmed', child: Text('Confirmed')),
                      DropdownMenuItem(value: 'checked_in', child: Text('Checked in')),
                      DropdownMenuItem(value: 'checked_out', child: Text('Checked out')),
                      DropdownMenuItem(value: 'cancelled', child: Text('Cancelled')),
                      DropdownMenuItem(value: 'no_show', child: Text('No show')),
                    ],
                    onChanged: (value) => setState(() => _reservationStatusFilter = value ?? ''),
                  ),
                );
              }
              final row = visibleRows[index - reservationHeaderRows - guestHeaderRows];
              final detail = row.entries.where((e) => !{'id','hotel_id','restaurant_id','updated_at'}.contains(e.key) && e.value != null)
                .take(3).map((e) => '${e.key.replaceAll('_',' ')}: ${e.value}').join(' · ');
              final rawImages = row['image_urls'];
              final imageUrls = _jsonList(rawImages);
              final imageUrl = imageUrls.isNotEmpty ? imageUrls.first.toString() : '';
              return Card(
                child: ListTile(
                  leading: widget.entityType == 'hotel_room' && imageUrl.startsWith('http')
                    ? ClipRRect(borderRadius: BorderRadius.circular(8), child: Image.network(imageUrl, width: 56, height: 56, fit: BoxFit.cover,
                        errorBuilder: (_, __, ___) => const Icon(Icons.bed_outlined)))
                    : null,
                  title: Text(_label(row)),
                  subtitle: Text(detail.isEmpty ? 'Stored on this device' : detail),
                  onTap: () => _edit(row),
                  trailing: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      if (widget.entityType == 'hotel_reservation')
                        IconButton(
                          tooltip: 'Edit reservation',
                          icon: const Icon(Icons.edit_outlined),
                          onPressed: () => _edit(row),
                        ),
                      PopupMenuButton<String>(
                    onSelected: (value) {
                      if (value == 'edit') { _edit(row); }
                      if (value == 'credentials') { _generateGuestPortalCredentials(row); }
                      if (value == 'deactivate') { _deactivate(row); }
                       if (value == 'archive_guest') { _archiveGuest(row); }
                       if (value == 'restore_guest') { _restoreGuest(row); }
                       if (value == 'guest_history') { _showGuestStayHistory(row); }
                       if (value == 'merge_guest') { _mergeGuest(row); }
                      if (value == 'confirm') { _changeReservationStatus(row, 'confirmed'); }
                      if (value == 'check_in') { _changeReservationStatus(row, 'checked_in'); }
                      if (value == 'check_out') { _changeReservationStatus(row, 'checked_out'); }
                      if (value == 'cancel') { _changeReservationStatus(row, 'cancelled'); }
                      if (value == 'no_show') { _changeReservationStatus(row, 'no_show'); }
                      if (value == 'room_history') { _showRoomHistory(row); }
                      if (value == 'room_available') { _changeRoomStatus(row, 'available'); }
                      if (value == 'room_cleaning') { _changeRoomStatus(row, 'cleaning'); }
                      if (value == 'room_maintenance') { _changeRoomStatus(row, 'maintenance'); }
                      if (value == 'room_blocked') { _changeRoomStatus(row, 'blocked'); }
                      if (value == 'housekeeping_start') { _changeHousekeepingStatus(row, 'in_progress'); }
                      if (value == 'housekeeping_complete') { _changeHousekeepingStatus(row, 'completed'); }
                      if (value == 'housekeeping_reopen') { _changeHousekeepingStatus(row, 'open'); }
                    },
                    itemBuilder: (_) {
                      final isReservation = widget.entityType == 'hotel_reservation';
                      final isRoom = widget.entityType == 'hotel_room';
                      final isHousekeeping = widget.entityType == 'hotel_housekeeping_task';
                       final isGuest = widget.entityType == 'hotel_guest';
                       final guestArchived = row['archived_at'] != null && row['archived_at'].toString().isNotEmpty;
                      final status = row['status']?.toString() ?? 'pending';
                      return [
                        const PopupMenuItem(value: 'edit', child: Text('Edit')),
                        if (isRoom) ...[
                          const PopupMenuItem(value: 'room_history', child: Text('View status history')),
                          const PopupMenuItem(value: 'room_available', child: Text('Mark available')),
                          const PopupMenuItem(value: 'room_cleaning', child: Text('Mark cleaning')),
                          const PopupMenuItem(value: 'room_maintenance', child: Text('Mark maintenance')),
                          const PopupMenuItem(value: 'room_blocked', child: Text('Block room')),
                        ],
                        if (isHousekeeping && status == 'open')
                          const PopupMenuItem(value: 'housekeeping_start', child: Text('Start cleaning')),
                        if (isHousekeeping && status == 'in_progress') ...[
                          const PopupMenuItem(value: 'housekeeping_complete', child: Text('Complete cleaning')),
                          const PopupMenuItem(value: 'housekeeping_reopen', child: Text('Reopen task')),
                        ],
                        if (isReservation && status == 'pending')
                          const PopupMenuItem(value: 'confirm', child: Text('Confirm reservation')),
                        if (isReservation && status == 'confirmed')
                          const PopupMenuItem(value: 'check_in', child: Text('Check in guest')),
                        if (isReservation && status == 'checked_in')
                          const PopupMenuItem(value: 'check_out', child: Text('Check out guest')),
                        if (isReservation && const {'pending', 'confirmed', 'checked_in', 'checked_out'}.contains(status))
                          const PopupMenuItem(value: 'credentials', child: Text('Generate guest portal credentials')),
                        if (isReservation && (status == 'pending' || status == 'confirmed')) ...[
                          const PopupMenuItem(value: 'cancel', child: Text('Cancel reservation')),
                          if (status == 'confirmed')
                            const PopupMenuItem(value: 'no_show', child: Text('Mark no-show')),
                        ],
                        if (isGuest) const PopupMenuItem(value: 'guest_history', child: Text('Reservation / stay history')),
                        if (isGuest && !guestArchived) const PopupMenuItem(value: 'merge_guest', child: Text('Merge duplicate into another profile')),
                        if (isGuest && guestArchived)
                          const PopupMenuItem(value: 'restore_guest', child: Text('Restore guest')),
                        if (isGuest && !guestArchived)
                          const PopupMenuItem(value: 'archive_guest', child: Text('Archive guest')),
                        if (!isReservation && !isGuest)
                          const PopupMenuItem(value: 'deactivate', child: Text('Deactivate')),
                      ];
                    },
                      ),
                    ],
                  ),
                ),
              );
            },
          ),
        );
      },
    ),
  );
}
