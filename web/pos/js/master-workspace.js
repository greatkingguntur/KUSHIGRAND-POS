import { loadMenu, saveMenuCategory, saveMenuItem, loadDiningTables, saveDiningTable, subscribeRestaurantChanges } from "./index.js";

const el = (id) => document.getElementById(id);
const node = (tag, text, className) => {
  const item = document.createElement(tag);
  if (text !== undefined) item.textContent = text;
  if (className) item.className = className;
  return item;
};

export async function mountMasterWorkspace({ client, restaurant }) {
  if (!client || !restaurant?.id) throw new Error("Master POS requires an authenticated restaurant context.");
  if (!["owner", "manager"].includes(restaurant.role)) throw new Error("Only restaurant owners and managers can open Master POS.");
  const section = el("masterWorkspace");
  if (!section) throw new Error("Master POS workspace container is missing.");
  section.classList.remove("hidden");
  el("masterTitle").textContent = restaurant.name + " · Master POS";
  const state = { categories: [], items: [], tables: [], disposed: false };
  const setMessage = (message, type = "notice") => {
    const target = el("masterMessage");
    target.className = type;
    target.textContent = message;
  };
  const list = (target, rows, renderRow, emptyText) => {
    target.replaceChildren();
    if (!rows.length) target.append(node("p", emptyText, "muted"));
    for (const row of rows) target.append(renderRow(row));
  };
  const render = () => {
    list(el("categoryList"), state.categories, (category) => {
      const row = node("div", category.name, "restaurant");
      row.append(node("span", category.is_active ? "Active" : "Inactive", "tag"));
      return row;
    }, "No categories yet.");
    const select = el("itemCategory");
    const selected = select.value;
    select.replaceChildren();
    select.append(new Option("Uncategorised", ""));
    for (const category of state.categories) select.append(new Option(category.name, category.id));
    if (state.categories.some((item) => item.id === selected)) select.value = selected;
    list(el("itemList"), state.items, (item) => {
      const row = node("div", undefined, "restaurant");
      const details = node("div");
      details.append(node("strong", item.name));
      details.append(node("div", "₹" + (item.price_paise / 100).toFixed(2), "muted"));
      row.append(details, node("span", item.is_available ? "Available" : "Unavailable", "tag"));
      return row;
    }, "No menu items yet.");
    list(el("tableList"), state.tables, (table) => {
      const row = node("div", undefined, "restaurant");
      const details = node("div");
      details.append(node("strong", table.name));
      details.append(node("div", table.section + " · " + table.capacity + " seats", "muted"));
      row.append(details, node("span", table.status, "tag"));
      return row;
    }, "No dining tables yet.");
  };
  const refresh = async () => {
    setMessage("Loading restaurant menu and dining floor…");
    try {
      const [menu, tables] = await Promise.all([
        loadMenu(client, restaurant.id, { includeUnavailable: true }),
        loadDiningTables(client, restaurant.id, { includeInactive: true }),
      ]);
      if (state.disposed) return;
      state.categories = menu.categories;
      state.items = menu.items;
      state.tables = tables;
      render();
      setMessage("Restaurant data is up to date.", "success");
    } catch (error) {
      setMessage(error.message || "Unable to load restaurant data.", "error");
    }
  };

  el("categoryForm").addEventListener("submit", async (event) => {
    event.preventDefault();
    const button = event.submitter;
    button.disabled = true;
    try {
      await saveMenuCategory(client, restaurant.id, { name: el("categoryName").value });
      el("categoryForm").reset();
      await refresh();
    } catch (error) { setMessage(error.message || "Unable to save category.", "error"); }
    finally { button.disabled = false; }
  });
  el("itemForm").addEventListener("submit", async (event) => {
    event.preventDefault();
    const button = event.submitter;
    button.disabled = true;
    try {
      const rupees = Number(el("itemPrice").value);
      if (!Number.isFinite(rupees) || rupees < 0 || Math.round(rupees * 100) > 2147483647) throw new Error("Enter a valid price.");
      await saveMenuItem(client, restaurant.id, {
        name: el("itemName").value,
        price_paise: Math.round(rupees * 100),
        category_id: el("itemCategory").value || null,
      });
      el("itemForm").reset();
      await refresh();
    } catch (error) { setMessage(error.message || "Unable to save menu item.", "error"); }
    finally { button.disabled = false; }
  });
  el("tableForm").addEventListener("submit", async (event) => {
    event.preventDefault();
    const button = event.submitter;
    button.disabled = true;
    try {
      await saveDiningTable(client, restaurant.id, {
        name: el("tableName").value,
        section: el("tableSection").value,
        capacity: Number(el("tableCapacity").value),
      });
      el("tableForm").reset();
      el("tableSection").value = "Main";
      el("tableCapacity").value = "2";
      await refresh();
    } catch (error) { setMessage(error.message || "Unable to save table.", "error"); }
    finally { button.disabled = false; }
  });
  el("refreshMaster").addEventListener("click", refresh);
  const unsubscribe = subscribeRestaurantChanges(client, restaurant.id, (change) => {
    if (!state.disposed && ["menu_categories", "menu_items", "menu_item_options", "dining_tables"].includes(change.table)) void refresh();
  }, ["menu_categories", "menu_items", "menu_item_options", "dining_tables"]);
  await refresh();
  return () => { state.disposed = true; unsubscribe(); };
}
