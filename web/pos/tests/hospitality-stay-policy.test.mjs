import test from "node:test";
import assert from "node:assert/strict";
import { validateStayTimes, canCheckIn, canCheckOut } from "../js/hospitality-stay-policy.js";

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