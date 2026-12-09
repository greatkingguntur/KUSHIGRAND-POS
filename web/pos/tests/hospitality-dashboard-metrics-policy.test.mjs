import test from "node:test";
import assert from "node:assert/strict";
import { summarizeHospitality, occupancyPercent } from "../js/hospitality-dashboard-metrics.js";

test("summarizes room, reservation and event dashboard metrics", () => {
  const result = summarizeHospitality({
    rooms: [
      { status: "available" },
      { status: "occupied" },
      { status: "occupied" },
      { status: "cleaning" },
      { status: "maintenance" },
    ],
    reservations: [
      { status: "pending", isArrival: true },
      { status: "confirmed", isDeparture: true },
      { status: "checked_in" },
      { status: "cancelled" },
    ],
    events: [
      { status: "inquiry" },
      { status: "tentative" },
      { status: "confirmed" },
      { status: "cancelled" },
    ],
  });

  assert.deepEqual(result, {
    rooms: { total: 5, available: 1, occupied: 2, cleaning: 1, maintenance: 1 },
    reservations: { active: 3, arrivals: 1, departures: 1 },
    events: { upcoming: 3 },
  });
});

test("calculates safe occupancy percentages", () => {
  assert.equal(occupancyPercent(2, 4), 50);
  assert.equal(occupancyPercent(9, 4), 100);
  assert.equal(occupancyPercent(-1, 4), 0);
  assert.equal(occupancyPercent(2, 0), 0);
  assert.equal(occupancyPercent(2, Number.NaN), 0);
});
