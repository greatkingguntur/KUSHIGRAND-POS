const TABLES = Object.freeze([
  "menu_categories", "menu_items", "menu_item_options", "dining_tables",
  "restaurant_orders", "restaurant_order_items", "kitchen_tickets", "kitchen_ticket_items", "payment_transactions",
]);
const RESTAURANT_ID_PATTERN=/^[A-Za-z0-9_-]{1,128}$/;
export function subscribeRestaurantChanges(client, restaurantId, onChange, tables = TABLES) {
  if (typeof restaurantId!=="string"||!RESTAURANT_ID_PATTERN.test(restaurantId)) throw new Error("A valid restaurant context is required for realtime updates.");
  if (typeof onChange !== "function") throw new Error("A realtime change callback is required.");
  if(!Array.isArray(tables)||tables.length===0)throw new Error("At least one supported realtime table is required.");
  const uniqueTables=[...new Set(tables)];
  for (const table of uniqueTables) {
    if (typeof table!=="string"||!TABLES.includes(table)) throw new Error("Unsupported realtime table: " + table);
  }
  const channel = client.channel("web-pos:" + restaurantId);
  for (const table of uniqueTables) {
    channel.on("postgres_changes", {
      event: "*", schema: "public", table, filter: "restaurant_id=eq." + restaurantId,
    }, (payload) => onChange({ table, ...payload }));
  }
  channel.subscribe();
  return () => { void client.removeChannel(channel); };
}
export { TABLES as REALTIME_POS_TABLES };

// Coalesce bursts while guaranteeing a fresh read after an in-flight query.
export function serializeRefresh(read) {
  let running = null;
  let queued = false;
  return function refresh() {
    queued = true;
    if (!running) {
      running = Promise.resolve().then(async () => {
        try {
          while (queued) {
            queued = false;
            await read();
          }
        } finally {
          running = null;
        }
      });
    }
    return running;
  };
}
