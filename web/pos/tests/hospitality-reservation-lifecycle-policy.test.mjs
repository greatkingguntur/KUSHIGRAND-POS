import test from "node:test";
import assert from "node:assert/strict";
import { canTransitionReservation, isReservationActive } from "../js/hospitality-reservation-lifecycle-policy.js";

test("reservation transitions allow only the declared lifecycle", () => {
  assert.equal(canTransitionReservation("pending", "confirmed"), true);
  assert.equal(canTransitionReservation("pending", "cancelled"), true);
  assert.equal(canTransitionReservation("confirmed", "checked_in"), true);
  assert.equal(canTransitionReservation("checked_in", "checked_out"), true);
  assert.equal(canTransitionReservation("checked_out", "confirmed"), false);
  assert.equal(canTransitionReservation("cancelled", "checked_in"), false);
  assert.equal(canTransitionReservation("unknown", "confirmed"), false);
});

test("active reservation states include pending, confirmed and checked-in only", () => {
  for (const state of ["pending", "confirmed", "checked_in"]) assert.equal(isReservationActive(state), true);
  for (const state of ["cancelled", "checked_out", "no_show", "unknown"]) assert.equal(isReservationActive(state), false);
});