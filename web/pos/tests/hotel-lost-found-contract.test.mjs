import test from "node:test";
import assert from "node:assert/strict";
import { readFile } from "node:fs/promises";
import { fileURLToPath } from "node:url";
import path from "node:path";

const root = path.resolve(path.dirname(fileURLToPath(import.meta.url)), "../../..");
const migration = await readFile(path.join(root, "supabase/migrations/202612310120_hotel_lost_found_management.sql"), "utf8");
const workspace = await readFile(path.join(root, "BalajiProduct/hotel-housekeeping-operations.html"), "utf8");

test("lost-and-found workflow exposes guarded custody transitions", () => {
  assert.match(migration, /hotel_transition_lost_found_item/);
  assert.match(migration, /claim_verified/);
  assert.match(migration, /hotel_lost_found_events/);
  assert.match(migration, /revoke update,delete on public\.hotel_lost_found_items from authenticated/i);
  assert.match(workspace, /hotel_transition_lost_found_item/);
});

test("lost-and-found workspace captures custody and claimant details", () => {
  assert.match(workspace, /lostCategory/);
  assert.match(workspace, /lostStorage/);
  assert.match(workspace, /lostHistoryTable/);
  assert.match(workspace, /claimant_contact/);
  assert.match(workspace, /identity and ownership evidence/);
});
