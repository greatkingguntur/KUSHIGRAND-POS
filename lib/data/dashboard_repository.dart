import 'app_database.dart';
import 'auth_repository.dart';

/// Read-only operational totals for the local device's dashboard.
/// Sales include captured payments only; no pending/failed payment is counted.
class DashboardRepository {
  DashboardRepository(this._database);
  final AppDatabase _database;

  Future<Map<String, Object?>> getSnapshot({required AuthSession actor}) async {
    final db = await _database.database;
    final users = await db.query('users', columns: ['is_active'],
      where: 'id = ?', whereArgs: [actor.user.id], limit: 1);
    if (users.isEmpty || users.single['is_active'] != 1) {
      throw const AuthException('Your account is inactive. Sign in again.');
    }
    if (!actor.can(PosPermission.viewOrders)) {
      throw const AuthException('You do not have permission to view the dashboard.');
    }
    final canViewAmounts = actor.can(PosPermission.viewSalesAmounts);
    final now = DateTime.now();
    final start = DateTime(now.year, now.month, now.day).toUtc().millisecondsSinceEpoch;
    final end = DateTime(now.year, now.month, now.day + 1).toUtc().millisecondsSinceEpoch;

    final sales = await db.rawQuery('''
      SELECT COALESCE(SUM(amount_paise), 0) AS sales_paise
      FROM payments
      WHERE status = 'captured' AND created_at_utc_ms >= ? AND created_at_utc_ms < ?
    ''', [start, end]);
    final orderCounts = await db.rawQuery('''
      SELECT COUNT(*) AS order_count,
        SUM(CASE WHEN status NOT IN ('completed', 'cancelled') THEN 1 ELSE 0 END) AS open_orders
      FROM orders WHERE created_at_utc_ms >= ? AND created_at_utc_ms < ?
    ''', [start, end]);
    final tableCounts = await db.rawQuery('''
      SELECT COUNT(DISTINCT o.table_id) AS occupied_tables
      FROM orders o
      JOIN dining_tables t ON t.id = o.table_id
      WHERE o.order_type = 'dine_in' AND o.status NOT IN ('completed', 'cancelled')
        AND t.is_active = 1
    ''');
    final kitchenCounts = await db.rawQuery("""
      SELECT COUNT(*) AS pending_kots FROM kot_tickets
      WHERE status IN ('queued', 'preparing')
    """);
    final recentOrders = await db.rawQuery('''
      SELECT o.id, o.order_number, o.order_type, o.status, o.payment_status,
        o.total_paise, o.created_at_utc_ms, t.name AS table_name
      FROM orders o LEFT JOIN dining_tables t ON t.id = o.table_id
      ORDER BY o.created_at_utc_ms DESC LIMIT 6
    ''');

    int value(List<Map<String, Object?>> rows, String key) =>
        (rows.first[key] as num?)?.toInt() ?? 0;

    return {
      'sales_paise': canViewAmounts ? value(sales, 'sales_paise') : null,
      'order_count': value(orderCounts, 'order_count'),
      'open_orders': value(orderCounts, 'open_orders'),
      'occupied_tables': value(tableCounts, 'occupied_tables'),
      'pending_kots': value(kitchenCounts, 'pending_kots'),
      'recent_orders': recentOrders.map((row) => canViewAmounts
          ? Map<String, Object?>.from(row)
          : <String, Object?>{
              for (final entry in row.entries)
                if (entry.key != 'total_paise' && entry.key != 'payment_status')
                  entry.key: entry.value,
            }).toList(),
      'day_start_utc_ms': start,
      'day_end_utc_ms': end,
    };
  }
}
