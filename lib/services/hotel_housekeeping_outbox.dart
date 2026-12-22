import 'dart:async';
import 'dart:convert';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

/// Durable, tenant-scoped retry queue for housekeeping writes.
/// Creates carry a client UUID so retrying after a lost response is idempotent.
class HotelHousekeepingOutbox {
  HotelHousekeepingOutbox._();
  static final instance = HotelHousekeepingOutbox._();
  static const _key = 'hotel_housekeeping_outbox_v1';
  bool _draining = false;

  Future<List<Map<String, dynamic>>> pending() async {
    final p = await SharedPreferences.getInstance();
    final raw = p.getString(_key);
    if (raw == null || raw.isEmpty) return [];
    try {
      return (jsonDecode(raw) as List).cast<Map<String, dynamic>>();
    } catch (_) {
      return [];
    }
  }

  Future<void> _save(List<Map<String, dynamic>> rows) async {
    final p = await SharedPreferences.getInstance();
    await p.setString(_key, jsonEncode(rows));
  }

  Future<void> enqueue({required String hotelId, required String operation,
    required String taskId, required Map<String, dynamic> values}) async {
    final rows = await pending();
    final index = rows.indexWhere((r) => r['hotel_id'] == hotelId && r['task_id'] == taskId && r['operation'] == operation);
    final entry = {'id': taskId, 'hotel_id': hotelId, 'operation': operation,
      'task_id': taskId, 'values': values, 'attempts': 0,
      'created_at': DateTime.now().toUtc().toIso8601String()};
    if (index >= 0) {
      rows[index] = entry;
    } else {
      rows.add(entry);
    }
    await _save(rows);
  }

  Future<void> drain(SupabaseClient db, String hotelId) async {
    if (_draining) return;
    _draining = true;
    try {
      final rows = await pending();
      final keep = <Map<String, dynamic>>[];
      for (final row in rows) {
        if (row['hotel_id'] != hotelId) { keep.add(row); continue; }
        try {
          if (row['operation'] == 'insert') {
            await db.from('hotel_housekeeping_tasks').upsert({
              'id': row['task_id'], 'hotel_id': hotelId,
              ...Map<String, dynamic>.from(row['values'] as Map)
            }, onConflict: 'id');
          } else if (row['operation'] == 'update') {
            await db.from('hotel_housekeeping_tasks')
              .update(Map<String, dynamic>.from(row['values'] as Map))
              .eq('id', row['task_id']).eq('hotel_id', hotelId);
          }
        } catch (_) {
          final attempts = (row['attempts'] as int? ?? 0) + 1;
          keep.add({...row, 'attempts': attempts});
        }
      }
      await _save(keep);
    } finally {
      _draining = false;
    }
  }
}
