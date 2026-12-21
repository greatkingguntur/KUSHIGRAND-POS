import 'dart:math';

// ignore: deprecated_member_use
import 'package:flutter/material.dart';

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

  static const _fields = <String, List<String>>{
    'hotel_room': ['room_number', 'operational_status', 'room_type_id'],
    'hotel_guest': ['full_name', 'email', 'phone', 'id_document_type', 'id_document_number'],
    'hotel_reservation': ['guest_id', 'check_in_date', 'check_out_date', 'status', 'source'],
    'hotel_room_type': ['name', 'description', 'base_rate_paise', 'max_occupancy'],
    'hotel_building': ['name', 'code'],
    'hotel_floor': ['name', 'floor_number'],
    'hotel_housekeeping_task': ['room_id', 'task_type', 'status', 'priority', 'notes'],
    'hotel_maintenance_request': ['room_id', 'title', 'description', 'priority', 'status'],
    'hotel_maintenance_work_order': ['request_id', 'title', 'status', 'assigned_to'],
    'hotel_guest_folio': ['reservation_id', 'guest_id', 'status', 'currency'],
    'hotel_folio_charge': ['folio_id', 'description', 'amount_paise', 'charge_type'],
    'hotel_folio_payment': ['folio_id', 'amount_paise', 'payment_method', 'reference'],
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
      final record = await _repository.get(entityType: widget.entityType, entityId: id);
      if (record != null && mounted) await _edit(record);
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

  Future<void> _edit([Map<String, Object?>? existing]) async {
    if (!mounted) return;
    final fields = _fields[widget.entityType] ?? ['name', 'description', 'status'];
    final controllers = <String, TextEditingController>{
      for (final field in fields)
        field: TextEditingController(text: existing?[field]?.toString() ?? ''),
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
                      child: TextField(
                        controller: controllers[field]!,
                        decoration: InputDecoration(
                          labelText: field.replaceAll('_', ' '),
                          border: const OutlineInputBorder(),
                        ),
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
              onPressed: () => Navigator.of(dialogContext).pop(true),
              child: const Text('Save locally'),
            ),
          ],
        ),
      );

      if (accepted != true || !mounted) return;

      final id = existing?['id']?.toString() ?? _newId();
      final payload = <String, Object?>{
        ...?existing,
        'id': id,
        'hotel_id': widget.hotelId,
        'restaurant_id': widget.restaurantId,
        'updated_at': DateTime.now().toUtc().toIso8601String(),
        for (final entry in controllers.entries)
          if (entry.value.text.trim().isNotEmpty) entry.key: entry.value.text.trim(),
      };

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

  String _label(Map<String, Object?> record) {
    for (final key in ['room_number', 'full_name', 'name', 'title', 'description', 'id']) {
      final value = record[key]?.toString();
      if (value != null && value.isNotEmpty) return value;
    }
    return 'Hotel record';
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: Text(widget.title)),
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
        if (rows.isEmpty) {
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
        return RefreshIndicator(
          onRefresh: _refresh,
          child: ListView.builder(
            padding: const EdgeInsets.fromLTRB(12, 12, 12, 88),
            itemCount: rows.length,
            itemBuilder: (context, index) {
              final row = rows[index];
              final detail = row.entries.where((e) => !{'id','hotel_id','restaurant_id','updated_at'}.contains(e.key) && e.value != null)
                .take(3).map((e) => '${e.key.replaceAll('_',' ')}: ${e.value}').join(' · ');
              return Card(
                child: ListTile(
                  title: Text(_label(row)),
                  subtitle: Text(detail.isEmpty ? 'Stored on this device' : detail),
                  onTap: () => _edit(row),
                  trailing: PopupMenuButton<String>(
                    onSelected: (value) {
                      if (value == 'edit') { _edit(row); }
                      if (value == 'deactivate') { _deactivate(row); }
                    },
                    itemBuilder: (_) => const [
                      PopupMenuItem(value: 'edit', child: Text('Edit')),
                      PopupMenuItem(value: 'deactivate', child: Text('Deactivate')),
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
