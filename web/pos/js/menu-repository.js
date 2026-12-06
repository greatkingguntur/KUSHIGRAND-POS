function requireRestaurantId(restaurantId) {
  if (!restaurantId || typeof restaurantId !== "string") throw new Error("A restaurant context is required.");
}

export async function loadMenu(client, restaurantId, { includeUnavailable = false } = {}) {
  requireRestaurantId(restaurantId);
  let categoriesQuery = client.from("menu_categories")
    .select("id,restaurant_id,name,sort_order,is_active")
    .eq("restaurant_id", restaurantId).order("sort_order").order("name");
  if (!includeUnavailable) categoriesQuery = categoriesQuery.eq("is_active", true);
  const [{ data: categories, error: categoryError }, itemsResult] = await Promise.all([
    categoriesQuery,
    (() => {
      let query = client.from("menu_items")
        .select("id,restaurant_id,category_id,name,description,price_paise,sku,image_url,is_available,sort_order")
        .eq("restaurant_id", restaurantId).order("sort_order").order("name");
      if (!includeUnavailable) query = query.eq("is_available", true);
      return query;
    })(),
  ]);
  if (categoryError) throw categoryError;
  if (itemsResult.error) throw itemsResult.error;
  const items = itemsResult.data || [];
  const { data: options, error: optionsError } = await client.from("menu_item_options")
    .select("id,restaurant_id,menu_item_id,option_type,name,price_delta_paise,is_active,sort_order")
    .eq("restaurant_id", restaurantId)
    .in("menu_item_id", items.map((item) => item.id).length ? items.map((item) => item.id) : ["00000000-0000-0000-0000-000000000000"])
    .order("sort_order").order("name");
  if (optionsError) throw optionsError;
  const optionsByItem = new Map();
  for (const option of options || []) {
    if (!includeUnavailable && !option.is_active) continue;
    const list = optionsByItem.get(option.menu_item_id) || [];
    list.push(option); optionsByItem.set(option.menu_item_id, list);
  }
  return {
    categories: categories || [],
    items: items.map((item) => ({ ...item, options: optionsByItem.get(item.id) || [] })),
  };
}

export async function saveMenuCategory(client, restaurantId, category) {
  requireRestaurantId(restaurantId);
  const payload = { restaurant_id: restaurantId, name: String(category.name || "").trim(), sort_order: category.sort_order ?? 0, is_active: category.is_active ?? true };
  if (!payload.name) throw new Error("Category name is required.");
  const query = category.id
    ? client.from("menu_categories").update(payload).eq("id", category.id).eq("restaurant_id", restaurantId)
    : client.from("menu_categories").insert(payload);
  const { data, error } = await query.select().single();
  if (error) throw error;
  return data;
}

export async function saveMenuItem(client, restaurantId, item) {
  requireRestaurantId(restaurantId);
  const price = Number(item.price_paise);
  if (!String(item.name || "").trim() || !Number.isSafeInteger(price) || price < 0) throw new Error("Enter a valid item name and price.");
  const payload = {
    restaurant_id: restaurantId, category_id: item.category_id || null,
    name: String(item.name).trim(), description: String(item.description || ""),
    price_paise: price, sku: item.sku || null, image_url: item.image_url || null,
    is_available: item.is_available ?? true, sort_order: item.sort_order ?? 0,
  };
  const query = item.id
    ? client.from("menu_items").update(payload).eq("id", item.id).eq("restaurant_id", restaurantId)
    : client.from("menu_items").insert(payload);
  const { data, error } = await query.select().single();
  if (error) throw error;
  return data;
}
