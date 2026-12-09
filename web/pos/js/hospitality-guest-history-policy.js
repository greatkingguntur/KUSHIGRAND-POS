export function normalizeGuestStayHistory(value) {
  if (!Array.isArray(value)) throw new Error("Guest stay history is unavailable.");
  return value
    .filter((row) => row && typeof row === "object" && ["active", "checked_out"].includes(row.status))
    .map((row) => {
      const checkIn = Date.parse(row.actual_check_in_at);
      const expectedOut = Date.parse(row.expected_check_out_at);
      const actualOut = row.actual_check_out_at == null ? null : Date.parse(row.actual_check_out_at);
      if (!Number.isFinite(checkIn) || !Number.isFinite(expectedOut) || expectedOut <= checkIn) {
        throw new Error("Guest stay history contains an invalid stay period.");
      }
      if (row.status === "checked_out" && (!Number.isFinite(actualOut) || actualOut < checkIn)) {
        throw new Error("Guest stay history contains an invalid checkout time.");
      }
      return {
        id: String(row.id || ""),
        status: row.status,
        room_number: row.room_number == null ? null : String(row.room_number),
        is_primary_guest: row.is_primary_guest === true,
        actual_check_in_at: new Date(checkIn).toISOString(),
        expected_check_out_at: new Date(expectedOut).toISOString(),
        actual_check_out_at: actualOut == null ? null : new Date(actualOut).toISOString(),
        reservation: row.reservation && typeof row.reservation === "object" ? row.reservation : null,
      };
    })
    .sort((a, b) => Date.parse(b.actual_check_in_at) - Date.parse(a.actual_check_in_at));
}
