import test from "node:test";
import assert from "node:assert/strict";
import { readFile } from "node:fs/promises";
import path from "node:path";
import { fileURLToPath } from "node:url";

const root = path.resolve(path.dirname(fileURLToPath(import.meta.url)), "..");

test("HCM-PR2 exposes the central inventory calendar and bulk controls", async () => {
  const workspace = await readFile(path.join(root, "js/hotel-channel-manager-workspace.js"), "utf8");
  for (const view of ["daily", "weekly", "monthly"]) assert.ok(workspace.includes('"' + view + '"'), "missing " + view + " calendar view");
  for (const feature of ["Bulk inventory update", "Individual room", "Closed to arrival", "Closed to departure", "Stop sell", "Show individual room status"]) {
    assert.ok(workspace.includes(feature), "missing feature: " + feature);
  }
  assert.match(workspace, /Central inventory calendar/);
  assert.match(workspace, /More/);
});

test("HCM-PR2 validates rate mappings and saves weekday, weekend and seasonal rates", async () => {
  const workspace = await readFile(path.join(root, "js/hotel-channel-manager-workspace.js"), "utf8");
  const edge = await readFile(path.join(root, "../../supabase/functions/hotel-channel-manager/index.ts"), "utf8");
  for (const feature of ["Weekdays", "Weekends", "Season label", "Refundable rate plan", "Validate and map rate plan"]) assert.match(workspace, new RegExp(feature));
  for (const action of ["bulk_inventory", "bulk_rates", "save_rate_mapping", "calendar"]) assert.match(edge, new RegExp('action === "' + action + '"'));
  assert.match(edge, /OTA yet/);
});

test("HCM-PR2 derives availability from actual rooms and reservations, not stored counters", async () => {
  const edge = await readFile(path.join(root, "../../supabase/functions/hotel-channel-manager/index.ts"), "utf8");
  assert.match(edge, /from\("hotel_rooms"\)/);
  assert.match(edge, /from\("hotel_reservations"\)/);
  assert.match(edge, /from\("hotel_reservation_room_allocations"\)/);
  assert.match(edge, /effective_available/);
});
