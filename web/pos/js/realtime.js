const TABLES = Object.freeze([
  "menu_categories", "menu_items", "menu_item_options", "dining_tables",
  "restaurant_orders", "restaurant_order_items", "kitchen_tickets", "payment_transactions",
]);

export function subscribeRestaurantChanges(client, restaurantId, onChange, tables = TABLES) {
  if (!restaurantId) throw new Error("A restaurant context is required for realtime updates.");
  if (typeof onChange !== "function") throw new Error("A realtime change callback is required.");
  const channel = client.channel("web-pos:" + restaurantId);
  for (const table of tables) {
    if (!TABLES.includes(table)) throw new Error("Unsupported realtime table: " + table);
    channel.on("postgres_changes", {
      event: "*", schema: "public", table, filter: "restaurant_id=eq." + restaurantId,
    }, (payload) => onChange({ table, ...payload }));
  }
  channel.subscribe();
  return () => { void client.removeChannel(channel); };
}

export { TABLES as REALTIME_POS_TABLES };
