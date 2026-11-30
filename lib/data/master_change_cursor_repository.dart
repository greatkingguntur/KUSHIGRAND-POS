import 'package:sqflite/sqflite.dart';

import 'app_database.dart';

/// Persists the last master-feed sequence fully applied by this terminal.
/// Call [advance] only after the corresponding changes have been committed
/// locally; a crash before then safely causes the page to be replayed.
class MasterChangeCursorRepository {
  MasterChangeCursorRepository(this._database);

  final AppDatabase _database;

  Future<int> read(String masterDeviceId) async {
    final id = masterDeviceId.trim();
    if (id.isEmpty) throw ArgumentError('Master device ID is required.');
    final rows = await (await _database.database).query(
      'master_change_cursors',
      columns: ['last_sequence'],
      where: 'master_device_id = ?',
      whereArgs: [id],
      limit: 1,
    );
    return rows.isEmpty ? 0 : rows.single['last_sequence'] as int;
  }

  Future<void> advance({
    required String masterDeviceId,
    required int expectedCurrent,
    required int nextSequence,
  }) async {
    final id = masterDeviceId.trim();
    if (id.isEmpty || expectedCurrent < 0 || nextSequence < expectedCurrent) {
      throw ArgumentError('Invalid master cursor update.');
    }
    final db = await _database.database;
    await db.transaction((txn) async {
      final rows = await txn.query(
        'master_change_cursors',
        columns: ['last_sequence'],
        where: 'master_device_id = ?',
        whereArgs: [id],
        limit: 1,
      );
      final current = rows.isEmpty ? 0 : rows.single['last_sequence'] as int;
      if (current != expectedCurrent) {
        throw StateError('Master change cursor moved; reload before advancing.');
      }
      if (nextSequence == current) return;
      await txn.insert('master_change_cursors', {
        'master_device_id': id,
        'last_sequence': nextSequence,
        'updated_at_utc_ms': DateTime.now().toUtc().millisecondsSinceEpoch,
      }, conflictAlgorithm: ConflictAlgorithm.replace);
    });
  }
}
