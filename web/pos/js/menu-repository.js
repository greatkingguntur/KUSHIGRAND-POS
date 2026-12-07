import { validateMenuCategory, validateMenuItem } from "./menu-policy.js";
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
  const itemIds = items.map((item) => item.id);
  const filterIds = itemIds.length ? itemIds : ["00000000-0000-0000-0000-000000000000"];
  const [optionsResult, groupsResult] = await Promise.all([
    client.from("menu_item_options")
      .select("id,restaurant_id,menu_item_id,option_group_id,option_type,name,price_delta_paise,is_active,sort_order")
      .eq("restaurant_id", restaurantId).in("menu_item_id", filterIds)
      .order("sort_order").order("name"),
    client.from("menu_option_groups")
      .select("id,restaurant_id,menu_item_id,name,option_type,selection_mode,is_required,min_selections,max_selections,sort_order,is_active")
      .eq("restaurant_id", restaurantId).in("menu_item_id", filterIds)
      .order("sort_order").order("name"),
  ]);
  if (optionsResult.error) throw optionsResult.error;
  if (groupsResult.error) throw groupsResult.error;
  const optionsByGroup = new Map();
  for (const option of optionsResult.data || []) {
    if (!includeUnavailable && !option.is_active) continue;
    const list = optionsByGroup.get(option.option_group_id) || [];
    list.push(option);
    optionsByGroup.set(option.option_group_id, list);
  }
  const groupsByItem = new Map();
  for (const group of groupsResult.data || []) {
    if (!includeUnavailable && !group.is_active) continue;
    const list = groupsByItem.get(group.menu_item_id) || [];
    list.push({ ...group, options: optionsByGroup.get(group.id) || [] });
    groupsByItem.set(group.menu_item_id, list);
  }
  return {
    categories: categories || [],
    items: items.map((item) => ({
      ...item,
      optionGroups: groupsByItem.get(item.id) || [],
      options: (groupsByItem.get(item.id) || []).flatMap((group) => group.options),
    })),
  };
}

export async function saveMenuCategory(client, restaurantId, category) {
  requireRestaurantId(restaurantId);
  const categoryError=validateMenuCategory(category);if(categoryError)throw new Error(categoryError);
  const payload = { restaurant_id: restaurantId, name: String(category.name || "").trim(), sort_order: category.sort_order ?? 0, is_active: category.is_active ?? true };
  const query = category.id
    ? client.from("menu_categories").update(payload).eq("id", category.id).eq("restaurant_id", restaurantId)
    : client.from("menu_categories").insert(payload);
  const { data, error } = await query.select().single();
  if (error) throw error;
  return data;
}

export async function saveMenuItem(client, restaurantId, item) {
  requireRestaurantId(restaurantId);
  const itemError=validateMenuItem(item);if(itemError)throw new Error(itemError);
  const price = Number(item.price_paise);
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

export async function saveMenuOptionGroup(client, restaurantId, group) {
  requireRestaurantId(restaurantId);
  const name = String(group.name || "").trim();
  const selectionMode = group.selection_mode === "single" ? "single" : "multiple";
  const min = Number(group.min_selections ?? 0);
  const max = Number(group.max_selections ?? (selectionMode === "single" ? 1 : 20));
  const required = Boolean(group.is_required);
  if (!group.menu_item_id || !name || !["variant", "addon"].includes(group.option_type)) throw new Error("Choose a menu item and enter a valid option group.");
  if (!Number.isInteger(min) || !Number.isInteger(max) || min < 0 || max < 1 || max > 20 || min > max) throw new Error("Option group selections must be between 0 and 20.");
  if (required && min < 1) throw new Error("A required option group must require at least one selection.");
  if (selectionMode === "single" && max !== 1) throw new Error("Single-select groups must have a maximum of one choice.");
  const payload = {
    restaurant_id: restaurantId, menu_item_id: group.menu_item_id, name,
    option_type: group.option_type, selection_mode: selectionMode,
    is_required: required, min_selections: min, max_selections: max,
    sort_order: Number.isInteger(group.sort_order) ? group.sort_order : 0,
    is_active: group.is_active ?? true,
  };
  const query = group.id
    ? client.from("menu_option_groups").update(payload).eq("id", group.id).eq("restaurant_id", restaurantId)
    : client.from("menu_option_groups").insert(payload);
  const { data, error } = await query.select().single();
  if (error) throw error;
  return data;
}

export async function saveMenuOption(client, restaurantId, option) {
  requireRestaurantId(restaurantId);
  const name = String(option.name || "").trim();
  const delta = Number(option.price_delta_paise ?? 0);
  if (!option.menu_item_id || !option.option_group_id || !name || !Number.isSafeInteger(delta) || Math.abs(delta) > 100000000) {
    throw new Error("Choose an option group and enter a valid option name and price adjustment.");
  }
  const payload = {
    restaurant_id: restaurantId, menu_item_id: option.menu_item_id,
    option_group_id: option.option_group_id, option_type: option.option_type,
    name, price_delta_paise: delta, is_active: option.is_active ?? true,
    sort_order: Number.isInteger(option.sort_order) ? option.sort_order : 0,
  };
  const query = option.id
    ? client.from("menu_item_options").update(payload).eq("id", option.id).eq("restaurant_id", restaurantId)
    : client.from("menu_item_options").insert(payload);
  const { data, error } = await query.select().single();
  if (error) throw error;
  return data;
}
