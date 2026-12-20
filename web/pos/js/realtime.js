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
  let disconnected=false, closed=false;
  const channel = client.channel("web-pos:" + restaurantId);
  for (const table of uniqueTables) {
    channel.on("postgres_changes", {
      event: "*", schema: "public", table, filter: "restaurant_id=eq." + restaurantId,
    }, (payload) => { if(!closed) onChange({ ...payload, table }); });
  }

  const recover=()=>{
    if(closed)return;
    disconnected=false;
    onChange({table:uniqueTables[0],eventType:"RESYNC"});
  };
  const visible=()=>{if(document.visibilityState==="visible")recover();};
  channel.subscribe(status=>{
    if(closed)return;

    if(status==="SUBSCRIBED" && disconnected)recover();
    if(["CHANNEL_ERROR","TIMED_OUT","CLOSED"].includes(status))disconnected=true;
  });
  globalThis.addEventListener?.("online",recover);
  globalThis.document?.addEventListener?.("visibilitychange",visible);
  return () => {
    if(closed)return;
    closed=true;
    globalThis.removeEventListener?.("online",recover);
    globalThis.document?.removeEventListener?.("visibilitychange",visible);
    void client.removeChannel(channel);
  };
}
export { TABLES as REALTIME_POS_TABLES };


const HOTEL_TABLES = Object.freeze([
  "hotel_properties", "hotel_buildings", "hotel_floors", "hotel_room_types",
  "hotel_rooms", "hotel_guests", "hotel_reservations", "hotel_room_operation_events",
  "hotel_guest_lifecycle_events", "hotel_guest_notification_outbox",
  "hotel_housekeeping_tasks", "hotel_maintenance_requests", "hotel_laundry_orders",
  "hotel_linen_items", "hotel_guest_folio_charges", "hotel_guest_folio_payments",
]);
const HOTEL_ID_PATTERN = /^[A-Za-z0-9_-]{1,128}$/;

/**
 * Hotel workspace realtime feed. Hotel tables are filtered by hotel_id rather
 * than restaurant_id, keeping property events isolated from other tenants.
 * On reconnect or tab return, callers must perform an authoritative resync.
 */
export function subscribeHotelChanges(client, hotelId, onChange, tables = HOTEL_TABLES) {
  if (typeof hotelId !== "string" || !HOTEL_ID_PATTERN.test(hotelId)) {
    throw new Error("A valid hotel context is required for realtime updates.");
  }
  if (typeof onChange !== "function") throw new Error("A realtime change callback is required.");
  if (!Array.isArray(tables) || tables.length === 0) {
    throw new Error("At least one supported hotel realtime table is required.");
  }
  const uniqueTables = [...new Set(tables)];
  for (const table of uniqueTables) {
    if (typeof table !== "string" || !HOTEL_TABLES.includes(table)) {
      throw new Error("Unsupported hotel realtime table: " + table);
    }
  }

  let disconnected = false;
  let closed = false;
  const channel = client.channel("web-hotel:" + hotelId);
  for (const table of uniqueTables) {
    channel.on("postgres_changes", {
      event: "*", schema: "public", table, filter: "hotel_id=eq." + hotelId,
    }, payload => { if (!closed) onChange({ ...payload, table }); });
  }
  const recover = () => {
    if (closed) return;
    disconnected = false;
    onChange({ table: uniqueTables[0], eventType: "RESYNC" });
  };
  const visible = () => {
    if (globalThis.document?.visibilityState === "visible") recover();
  };
  channel.subscribe(status => {
    if (closed) return;
    if (status === "SUBSCRIBED" && disconnected) recover();
    if (["CHANNEL_ERROR", "TIMED_OUT", "CLOSED"].includes(status)) disconnected = true;
  });
  globalThis.addEventListener?.("online", recover);
  globalThis.document?.addEventListener?.("visibilitychange", visible);
  return () => {
    if (closed) return;
    closed = true;
    globalThis.removeEventListener?.("online", recover);
    globalThis.document?.removeEventListener?.("visibilitychange", visible);
    void client.removeChannel(channel);
  };
}
export { HOTEL_TABLES as REALTIME_HOTEL_TABLES };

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
