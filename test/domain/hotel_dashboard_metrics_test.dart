import 'package:flutter_test/flutter_test.dart';
import 'package:kushigrand_pos/domain/hotel_dashboard_metrics.dart';

void main() {
  group('HotelDashboardMetrics', () {
    test('normalizes room statuses and handles missing values', () {
      expect(HotelDashboardMetrics.roomStatus(' Available '), 'available');
      expect(HotelDashboardMetrics.roomStatus(null), 'unknown');
      expect(HotelDashboardMetrics.roomStatus(''), 'unknown');
    });

    test('counts rooms by normalized operational status', () {
      final rooms = <Map<String, Object?>>[
        {'operational_status': 'available'},
        {'operational_status': 'Available'},
        {'operational_status': 'occupied'},
        {'operational_status': null},
      ];
      expect(HotelDashboardMetrics.countRoomsWithStatus(rooms, 'AVAILABLE'), 2);
      expect(HotelDashboardMetrics.countRoomsWithStatus(rooms, 'occupied'), 1);
      expect(HotelDashboardMetrics.countRoomsWithStatus(rooms, 'blocked'), 0);
    });

    test('matches date-only and timestamp reservation values', () {
      final date = DateTime(2026, 12, 23);
      expect(HotelDashboardMetrics.matchesDate('2026-12-23', date), isTrue);
      expect(HotelDashboardMetrics.matchesDate('2026-12-23T14:30:00Z', date), isTrue);
      expect(HotelDashboardMetrics.matchesDate('2026-12-24', date), isFalse);
      expect(HotelDashboardMetrics.matchesDate(null, date), isFalse);
      expect(HotelDashboardMetrics.matchesDate('not-a-date', date), isFalse);
    });
  });
}
