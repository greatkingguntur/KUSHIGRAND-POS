import test from "node:test";
import assert from "node:assert/strict";
import { loadMenu, saveMenuOptionGroup, saveMenuOption } from "../js/menu-repository.js";

const rows = {
  menu_categories: [{ id: "cat-1", restaurant_id: "restaurant-1", name: "Drinks", sort_order: 0, is_active: true }],
  menu_items: [{ id: "item-1", restaurant_id: "restaurant-1", category_id: "cat-1", name: "Tea", price_paise: 1500, is_available: true }],
  menu_option_groups: [
    { id: "group-1", restaurant_id: "restaurant-1", menu_item_id: "item-1", name: "Size", option_type: "variant", selection_mode: "single", is_required: true, min_selections: 1, max_selections: 1, sort_order: 0, is_active: true },
    { id: "group-2", restaurant_id: "restaurant-1", menu_item_id: "item-1", name: "Add-ons", option_type: "addon", selection_mode: "multiple", is_required: false, min_selections: 0, max_selections: 3, sort_order: 1, is_active: true },
    { id: "group-hidden", restaurant_id: "restaurant-1", menu_item_id: "item-1", name: "Hidden", option_type: "addon", selection_mode: "multiple", is_required: false, min_selections: 0, max_selections: 3, sort_order: 2, is_active: false }
  ],
  menu_item_options: [
    { id: "opt-small", restaurant_id: "restaurant-1", menu_item_id: "item-1", option_group_id: "group-1", option_type: "variant", name: "Small", price_delta_paise: 0, is_active: true, sort_order: 0 },
    { id: "opt-large", restaurant_id: "restaurant-1", menu_item_id: "item-1", option_group_id: "group-1", option_type: "variant", name: "Large", price_delta_paise: 500, is_active: true, sort_order: 1 },
    { id: "opt-sugar", restaurant_id: "restaurant-1", menu_item_id: "item-1", option_group_id: "group-2", option_type: "addon", name: "Extra sugar", price_delta_paise: 100, is_active: true, sort_order: 0 },
    { id: "opt-disabled", restaurant_id: "restaurant-1", menu_item_id: "item-1", option_group_id: "group-hidden", option_type: "addon", name: "Disabled", price_delta_paise: 0, is_active: false, sort_order: 0 }
  ]
};

function clientFor(data) {
  return {
    from(table) {
      const query = {
        select() { return this; },
        eq() { return this; },
        in() { return this; },
        order() { return this; },
        then(resolve, reject) {
          return Promise.resolve({ data: data[table] || [], error: null }).then(resolve, reject);
        }
      };
      return query;
    }
  };
}

test("loadMenu returns option groups and their selection rules with active choices", async () => {
  const menu = await loadMenu(clientFor(rows), "restaurant-1");
  assert.equal(menu.items.length, 1);
  const item = menu.items[0];
  assert.equal(item.optionGroups.length, 2);
  assert.equal(item.optionGroups[0].name, "Size");
  assert.equal(item.optionGroups[0].selection_mode, "single");
  assert.equal(item.optionGroups[0].is_required, true);
  assert.equal(item.optionGroups[0].min_selections, 1);
  assert.equal(item.optionGroups[0].max_selections, 1);
  assert.deepEqual(item.optionGroups[0].options.map(option => option.name), ["Small", "Large"]);
  assert.equal(item.optionGroups[1].selection_mode, "multiple");
  assert.deepEqual(item.optionGroups[1].options.map(option => option.name), ["Extra sugar"]);
  assert.equal(item.options.length, 3);
});

test("loadMenu includes inactive option groups only for management views", async () => {
  const menu = await loadMenu(clientFor(rows), "restaurant-1", { includeUnavailable: true });
  const item = menu.items[0];
  assert.equal(item.optionGroups.length, 3);
  assert.equal(item.optionGroups[2].name, "Hidden");
  assert.equal(item.optionGroups[2].options[0].is_active, false);
});

test("saveMenuOptionGroup enforces single and required group constraints", async () => {
  const client = { from: () => { throw new Error("Invalid group must fail before writing."); } };
  await assert.rejects(
    () => saveMenuOptionGroup(client, "restaurant-1", { menu_item_id: "item-1", name: "Size", option_type: "variant", selection_mode: "single", min_selections: 0, max_selections: 2 }),
    /Single-select groups must have a maximum of one choice/
  );
  await assert.rejects(
    () => saveMenuOptionGroup(client, "restaurant-1", { menu_item_id: "item-1", name: "Size", option_type: "variant", selection_mode: "multiple", is_required: true, min_selections: 0, max_selections: 3 }),
    /required option group must require at least one/
  );
});

test("saveMenuOptionGroup and saveMenuOption write tenant-scoped group relationships", async () => {
  const writes = [];
  const client = {
    from(table) {
      const query = {
        insert(payload) { writes.push({ table, payload }); return this; },
        update(payload) { writes.push({ table, payload }); return this; },
        eq() { return this; },
        select() { return this; },
        single: async () => ({ data: writes.at(-1).payload, error: null })
      };
      return query;
    }
  };
  const group = await saveMenuOptionGroup(client, "restaurant-1", {
    menu_item_id: "item-1", name: "Size", option_type: "variant",
    selection_mode: "single", is_required: true, min_selections: 1, max_selections: 1
  });
  assert.equal(group.restaurant_id, "restaurant-1");
  assert.equal(group.max_selections, 1);
  const option = await saveMenuOption(client, "restaurant-1", {
    menu_item_id: "item-1", option_group_id: "group-1", option_type: "variant",
    name: "Large", price_delta_paise: 500
  });
  assert.equal(option.option_group_id, "group-1");
  assert.equal(option.price_delta_paise, 500);
  assert.deepEqual(writes.map(write => write.table), ["menu_option_groups", "menu_item_options"]);
});
