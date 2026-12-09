import test from "node:test";
import assert from "node:assert/strict";
import { normalizeGuestStayHistory } from "../js/hospitality-guest-history-policy.js";

test("normalizes and sorts guest stays newest first", () => {
  const rows = normalizeGuestStayHistory([
    { id: "old", status: "checked_out", actual_check_in_at: "2026-01-01T10:00:00Z", expected_check_out_at: "2026-01-02T10:00:00Z", actual_check_out_at: "2026-01-02T09:00:00Z" },
    { id: "new", status: "active", actual_check_in_at: "2026-02-01T10:00:00Z", expected_check_out_at: "2026-02-02T10:00:00Z", actual_check_out_at: null, room_number: 101 }
  ]);
  assert.deepEqual(rows.map((row) => row.id), ["new", "old"]);
  assert.equal(rows[0].room_number, "101");
  assert.equal(rows[0].actual_check_out_at, null);
});

test("rejects malformed history and inconsistent stay periods", () => {
  assert.throws(() => normalizeGuestStayHistory(null), /unavailable/);
  assert.throws(() => normalizeGuestStayHistory([{ status: "active", actual_check_in_at: "bad", expected_check_out_at: "2026-01-02T10:00:00Z" }]), /invalid stay period/);
  assert.throws(() => normalizeGuestStayHistory([{ status: "checked_out", actual_check_in_at: "2026-01-02T10:00:00Z", expected_check_out_at: "2026-01-03T10:00:00Z", actual_check_out_at: "2026-01-01T10:00:00Z" }]), /invalid checkout time/);
  assert.deepEqual(normalizeGuestStayHistory([{ status: "unknown" }]), []);
});
