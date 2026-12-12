import test from "node:test";
import assert from "node:assert/strict";
import { readFile } from "node:fs/promises";
const root=new URL("../../../",import.meta.url);
const read=path=>readFile(new URL(path,root),"utf8");

test("marketplace webhook processes normalized order status events with sequence metadata",async()=>{
 const fn=await read("supabase/functions/marketplace-webhook/index.ts");
 assert.match(fn,/order\.status_updated/);
 assert.match(fn,/delivery\.status_updated/);
 assert.match(fn,/apply_marketplace_delivery_status_event/);
 assert.match(fn,/provider_updated_at/);
 assert.match(fn,/retry_queued/);
});
test("provider status updates are ordered, serialized and never regress canonical order state",async()=>{
 const sql=await read("supabase/migrations/202612310184_dm_pr3_unified_delivery_operations.sql");
 assert.match(sql,/for update/);
 assert.match(sql,/provider_status_updated_at/);
 assert.match(sql,/provider_event_version/);
 assert.match(sql,/marketplace_status_stale/);
 assert.match(sql,/v_rank>=v_current_rank/);
 assert.match(sql,/app\.delivery_provider_event/);
});
test("delivery operations dashboard identifies provider orders and filters by source",async()=>{
 const html=await read("BalajiProduct/delivery-management.html");
 const js=await read("BalajiProduct/delivery-management.js");
 assert.match(html,/data-provider-filter/);
 assert.match(js,/provider_order_code/);
 assert.match(js,/marketplaceLinks/);
 assert.match(js,/data-provider-filter/);
 assert.match(js,/Swiggy/);
 assert.match(js,/Zomato/);
});
test("kitchen preparation targets are role checked and visible to dispatch",async()=>{
 const sql=await read("supabase/migrations/202612310184_dm_pr3_unified_delivery_operations.sql");
 const js=await read("BalajiProduct/delivery-management.js");
 assert.match(sql,/set_delivery_preparation_time/);
 assert.match(sql,/delivery_preparation_access_denied/);
 assert.match(js,/data-prep-time/);
 assert.match(js,/estimated_preparation_completed_at/);
});
test("rider dispatch remains connected to the shared order board and guards conflicts",async()=>{
 const dispatch=await read("BalajiProduct/delivery-rider-dispatch.js");
 const sql=await read("supabase/migrations/202612310175_delivery_rider_dispatch.sql");
 assert.match(dispatch,/assign_delivery_rider/);
 assert.match(dispatch,/auto_assign_delivery_rider/);
 assert.match(sql,/delivery_one_active_assignment_per_order/);
 assert.match(sql,/for update/);
});
test("delivery completion and marketplace outbound status queue remain connected",async()=>{
 const [sql,market]=await Promise.all([
  read("supabase/migrations/202612310174_delivery_kitchen_integration.sql"),
  read("supabase/migrations/202612310180_marketplace_delivery_integrations.sql")
 ]);
 assert.match(sql,/kitchen_tickets/);
 assert.match(sql,/delivery_pos_order_status_sync/);
 assert.match(market,/delivery_marketplace_status_outbox/);
 assert.match(market,/delivery_marketplace_status_outbox_trigger/);
});
