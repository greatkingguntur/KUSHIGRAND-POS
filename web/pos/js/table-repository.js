function requireRestaurantId(restaurantId) {
  if (!restaurantId || typeof restaurantId !== "string") throw new Error("A restaurant context is required.");
}

export async function loadDiningTables(client, restaurantId, { includeInactive = false } = {}) {
  requireRestaurantId(restaurantId);
  let query = client.from("dining_tables")
    .select("id,restaurant_id,name,section,capacity,status,sort_order,updated_at")
    .eq("restaurant_id", restaurantId).order("section").order("sort_order").order("name");
  if (!includeInactive) query = query.neq("status", "inactive");
  const { data, error } = await query;
  if (error) throw error;
  return data || [];
}

export async function saveDiningTable(client, restaurantId, table) {
  requireRestaurantId(restaurantId);
  const capacity = Number(table.capacity);
  const name = String(table.name || "").trim();
  if (!name || !Number.isInteger(capacity) || capacity < 1 || capacity > 100) {
    throw new Error("Enter a table name and a capacity from 1 to 100.");
  }
  const payload = {
    restaurant_id: restaurantId, name, section: String(table.section || "Main").trim() || "Main",
    capacity, status: table.status || "available", sort_order: table.sort_order ?? 0,
  };
  const query = table.id
    ? client.from("dining_tables").update(payload).eq("id", table.id).eq("restaurant_id", restaurantId)
    : client.from("dining_tables").insert(payload);
  const { data, error } = await query.select().single();
  if (error) throw error;
  return data;
}
