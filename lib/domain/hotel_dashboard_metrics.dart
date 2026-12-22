/// Pure date and room-status helpers shared by the native hotel dashboard.
class HotelDashboardMetrics {
  const HotelDashboardMetrics._();

  static String roomStatus(Object? raw) {
    final value = raw?.toString().trim().toLowerCase() ?? '';
    return value.isEmpty ? 'unknown' : value;
  }

  static bool matchesDate(Object? raw, DateTime date) {
    if (raw == null) return false;
    final parsed = DateTime.tryParse(raw.toString());
    return parsed != null &&
        parsed.year == date.year &&
        parsed.month == date.month &&
        parsed.day == date.day;
  }

  static int countRoomsWithStatus(
    Iterable<Map<String, Object?>> rooms,
    String status,
  ) {
    final expected = roomStatus(status);
    return rooms.where((room) => roomStatus(room['operational_status']) == expected).length;
  }
}
