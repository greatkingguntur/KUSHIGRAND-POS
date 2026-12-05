import 'app_database.dart';
import 'auth_repository.dart';

/// Date-bounded local-device sales figures. Captures and refunds are grouped
/// by their own transaction timestamps, so a later refund is not backdated.
class SalesReportRepository {
  SalesReportRepository(this._database);
  final AppDatabase _database;

  Future<Map<String, Object?>> getReport({
    required AuthSession actor,
    required DateTime startDate,
    required DateTime endDate,
  }) async {
    final start = DateTime(startDate.year, startDate.month, startDate.day)
        .toUtc().millisecondsSinceEpoch;
    final endExclusive = DateTime(endDate.year, endDate.month, endDate.day + 1)
        .toUtc().millisecondsSinceEpoch;
    if (endExclusive <= start) {
      throw ArgumentError('End date must be on or after start date.');
    }
    if (!actor.can(PosPermission.viewSalesAmounts)) {
      throw const AuthException('You do not have permission to view sales reports.');
    }
    final db = await _database.database;
    final users = await db.query('users', columns: ['is_active'],
      where: 'id = ?', whereArgs: [actor.user.id], limit: 1);
    if (users.isEmpty || users.single['is_active'] != 1) {
      throw const AuthException('Your account is inactive. Sign in again.');
    }
    final totals = await db.rawQuery('''
      SELECT
        COALESCE((SELECT SUM(amount_paise) FROM payments
          WHERE status IN ('captured', 'refunded') AND created_at_utc_ms >= ? AND created_at_utc_ms < ?), 0) AS captured_paise,
        COALESCE((SELECT SUM(amount_paise) FROM refunds
          WHERE created_at_utc_ms >= ? AND created_at_utc_ms < ?), 0) AS refunded_paise,
        (SELECT COUNT(*) FROM orders
          WHERE created_at_utc_ms >= ? AND created_at_utc_ms < ?
          AND status != 'cancelled') AS order_count,
        (SELECT COUNT(*) FROM orders
          WHERE created_at_utc_ms >= ? AND created_at_utc_ms < ?
          AND status = 'cancelled') AS cancelled_count
    ''', [start, endExclusive, start, endExclusive, start, endExclusive, start, endExclusive]);
    final methods = await db.rawQuery('''
      SELECT payment_method, SUM(captured_paise) AS captured_paise,
        SUM(refunded_paise) AS refunded_paise
      FROM (
        SELECT CASE WHEN payment_provider = 'razorpay' THEN 'razorpay' ELSE payment_method END AS payment_method,
          amount_paise AS captured_paise, 0 AS refunded_paise
        FROM payments
        WHERE status IN ('captured', 'refunded') AND created_at_utc_ms >= ? AND created_at_utc_ms < ?
        UNION ALL
        SELECT CASE WHEN p.payment_provider = 'razorpay' THEN 'razorpay' ELSE p.payment_method END AS payment_method,
          0 AS captured_paise, r.amount_paise AS refunded_paise
        FROM refunds r JOIN payments p ON p.id = r.payment_id
        WHERE r.created_at_utc_ms >= ? AND r.created_at_utc_ms < ?
      )
      GROUP BY payment_method
      ORDER BY payment_method
    ''', [start, endExclusive, start, endExclusive]);
    final items = methods.map((row) {
      final captured = (row['captured_paise'] as num).toInt();
      final refunded = (row['refunded_paise'] as num).toInt();
      return <String, Object?>{
        'payment_method': row['payment_method'],
        'captured_paise': captured,
        'refunded_paise': refunded,
        'net_paise': captured - refunded,
      };
    }).toList();
    final total = totals.single;
    final captured = (total['captured_paise'] as num).toInt();
    final refunded = (total['refunded_paise'] as num).toInt();
    return {
      'captured_paise': captured,
      'refunded_paise': refunded,
      'net_paise': captured - refunded,
      'order_count': (total['order_count'] as num).toInt(),
      'cancelled_count': (total['cancelled_count'] as num).toInt(),
      'payment_methods': items,
      'start_utc_ms': start,
      'end_exclusive_utc_ms': endExclusive,
    };
  }
}
