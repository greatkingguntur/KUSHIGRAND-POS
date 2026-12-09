import test from "node:test";
import assert from "node:assert/strict";
import { ROOM_STATUSES, canTransitionRoom, canDeactivateRoom } from "../js/hospitality-room-state-policy.js";

test("room status catalogue and transitions are explicit", () => {
  assert.deepEqual(ROOM_STATUSES, ["available", "reserved", "occupied", "checkout_pending", "cleaning", "maintenance"]);
  assert.equal(canTransitionRoom("available", "reserved"), true);
  assert.equal(canTransitionRoom("occupied", "cleaning"), true);
  assert.equal(canTransitionRoom("cleaning", "available"), true);
  assert.equal(canTransitionRoom("available", "checkout_pending"), false);
  assert.equal(canTransitionRoom("maintenance", "occupied"), false);
  assert.equal(canTransitionRoom("unknown", "available"), false);
});

test("rooms cannot be deactivated while in an active guest lifecycle", () => {
  for (const state of ["reserved", "occupied", "checkout_pending"]) assert.equal(canDeactivateRoom(state), false);
  for (const state of ["available", "cleaning", "maintenance", "unknown"]) assert.equal(canDeactivateRoom(state), true);
});