import test from "node:test";
import assert from "node:assert/strict";
import { readFile } from "node:fs/promises";
import path from "node:path";
import { fileURLToPath } from "node:url";

const root = path.resolve(path.dirname(fileURLToPath(import.meta.url)), "../../BalajiProduct");

test("Hotel inventory workspace is a distinct hotel entry point", async () => {
  const [page, master, dashboard] = await Promise.all([
    readFile(path.join(root, "hotel-inventory.html"), "utf8"),
    readFile(path.join(root, "hotel-master-pos.html"), "utf8"),
    readFile(path.join(root, "hotel-dashboard.html"), "utf8"),
  ]);
  assert.match(page, /data-pos-workspace="master"/);
  assert.match(page, /hotel_properties/);
  assert.match(page, /restaurant_memberships/);
  assert.match(page, /hotel-inventory/);
  assert.match(master, /hotel-inventory\.html/);
  assert.match(dashboard, /hotel-inventory\.html/);
  assert.match(page, /master-pos-inventory\.js/);
  assert.match(page, /master-pos-purchases\.js/);
});

test("Hotel inventory reporting is tenant-scoped and exposes stock movement history", async () => {
  const page = await readFile(path.join(root, "hotel-inventory.html"), "utf8");
  for (const table of ["menu_items", "ingredients", "purchases", "stock_movements", "ingredient_movements"]) {
    assert.match(page, new RegExp('from\\("' + table + '"\\)'));
    assert.match(page, /\.eq\("restaurant_id",id\)/);
  }
  assert.match(page, /Export stock movements CSV/);
  assert.match(page, /movementType/);
  assert.match(page, /restaurant_memberships/);
  assert.match(page, /\["owner","manager"\]/);
});
