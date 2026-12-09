import test from "node:test";
import assert from "node:assert/strict";
import { validateHousekeepingTask, nextRoomStatusAfterCleaning } from "../js/hospitality-housekeeping-policy.js";

test("housekeeping task validates room, type, assignee and due time", () => {
  assert.deepEqual(validateHousekeepingTask({ roomId: "r1", taskType: "cleaning" }), {
    roomId: "r1", taskType: "cleaning", assigneeId: null
  });
  assert.equal(validateHousekeepingTask({ roomId: "r1", taskType: "inspection", assigneeId: "staff1", dueAt: "2026-12-10T09:00:00Z" }).assigneeId, "staff1");
  for (const task of [
    {}, { roomId: "r1", taskType: "unknown" }, { roomId: "r1", taskType: "cleaning", assigneeId: " " },
    { roomId: "r1", taskType: "cleaning", dueAt: "invalid" }
  ]) assert.throws(() => validateHousekeepingTask(task));
});

test("cleaning outcome determines the next room status", () => {
  assert.equal(nextRoomStatusAfterCleaning(true), "available");
  assert.equal(nextRoomStatusAfterCleaning(false), "maintenance");
});