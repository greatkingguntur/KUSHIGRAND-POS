import test from "node:test";
import assert from "node:assert/strict";
import { validateRoomServiceOrder, roomServiceDestination } from "../js/hospitality-room-service-policy.js";

test("room service order normalizes valid line items and notes", () => {
  assert.deepEqual(validateRoomServiceOrder({
    roomId: "r101", items: [{ itemId: "tea", quantity: "2" }], notes: "  No sugar  "
  }), { roomId: "r101", items: [{ itemId: "tea", quantity:  2 }], notes: "No sugar" });
});

test("room service order rejects missing room, empty items and invalid quantities", () => {
  for (const order of [
    {}, { roomId: "r1", items: [] }, { roomId: "r1", items: [{ itemId: "tea", quantity: 0 }] },
    { roomId: "r1", items: [{ itemId: "tea", quantity: 1.5 }] },
    { roomId: "r1", items: [{ itemId: "", quantity: 1 }] },
    { roomId: "r1", items: [{ itemId: "tea", quantity: 1000 }] }
  ]) assert.throws(() => validateRoomServiceOrder(order));
});

test("room service destination falls back to general kitchen", () => {
  assert.equal(roomServiceDestination("grill"), "grill");
  assert.equal(roomServiceDestination(null), "general_kitchen");
});