import test from "node:test";
import assert from "node:assert/strict";
import { validateStayTimes, canCheckIn, canCheckOut, validateActualCheckoutTime } from "../js/hospitality-stay-policy.js";

test("stay time validation normalizes valid dates and rejects invalid ranges", () => {
  assert.deepEqual(validateStayTimes("2026-12-10T10:00:00Z", "2026-12-11T10:00:00Z"), {
    checkIn: "2026-12-10T10:00:00.000Z",
    checkOut: "2026-12-11T10:00:00.000Z",
  });
  assert.throws(() => validateStayTimes("not-a-date", "2026-12-11T10:00:00Z"), /Checkout must be later/);
  assert.throws(() => validateStayTimes("2026-12-11T10:00:00Z", "2026-12-11T10:00:00Z"), /Checkout must be later/);
  assert.throws(() => validateStayTimes("2026-12-12T10:00:00Z", "2026-12-11T10:00:00Z"), /Checkout must be later/);
});

test("check-in and check-out require compatible reservation and room states", () => {
  assert.equal(canCheckIn("confirmed", "available"), true);
  assert.equal(canCheckIn("pending", "reserved"), true);
  assert.equal(canCheckIn("cancelled", "available"), false);
  assert.equal(canCheckIn("confirmed", "occupied"), false);
  assert.equal(canCheckOut("checked_in", "occupied"), true);
  assert.equal(canCheckOut("confirmed", "occupied"), false);
  assert.equal(canCheckOut("checked_in", "available"), false);
});
test("actual checkout is validated and classified against expected checkout", () => {
  const checkIn = "2026-12-10T10:00:00Z";
  const expected = "2026-12-11T10:00:00Z";
  assert.equal(validateActualCheckoutTime("2026-12-11T09:00:00Z", checkIn, expected).classification, "early");
  assert.equal(validateActualCheckoutTime(expected, checkIn, expected).classification, "on_time");
  assert.equal(validateActualCheckoutTime("2026-12-11T11:00:00Z", checkIn, expected).classification, "late");
  assert.throws(() => validateActualCheckoutTime("2026-12-10T09:00:00Z", checkIn, expected), /at or after check-in/);
  assert.throws(() => validateActualCheckoutTime("bad", checkIn, expected), /at or after check-in/);
});
