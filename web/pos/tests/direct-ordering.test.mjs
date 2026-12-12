import test from "node:test";
import assert from "node:assert/strict";
import { readFile } from "node:fs/promises";

const root = new URL("../../../", import.meta.url);
const read = (path) => readFile(new URL(path, root), "utf8");

test("Direct storefront uses public menu and server-priced checkout RPCs", async () => {
  const page = await read("BalajiProduct/direct-order.html");
  const js = await read("BalajiProduct/direct-ordering.js");
  assert.match(page, /data-checkout/);
  assert.match(page, /direct-ordering\.js/);
  assert.match(js, /get_direct_order_menu/);
  assert.match(js, /create_direct_order/);
  assert.match(js, /crypto\.randomUUID/);
});

test("customer checkout sends item and option identifiers, never browser prices", async () => {
  const js = await read("BalajiProduct/direct-ordering.js");
  assert.match(js, /menu_item_id:x\.menu_item_id,quantity:x\.quantity,option_ids:x\.option_ids/);
  assert.doesNotMatch(js, /p_total_paise|p_unit_price_paise/);
});

test("customer tracking page uses the opaque token RPC only", async () => {
  const js = await read("BalajiProduct/direct-order-tracking.js");
  assert.match(js, /get_direct_order_tracking/);
  assert.doesNotMatch(js, /from\(["']delivery_orders["']\)/);
});

test("Razorpay secrets are read only by the Edge Function", async () => {
  const fn = await read("supabase/functions/direct-order-payments/index.ts");
  const storefront = await read("BalajiProduct/direct-ordering.js");
  assert.match(fn, /RAZORPAY_KEY_SECRET/);
  assert.match(fn, /RAZORPAY_WEBHOOK_SECRET/);
  assert.match(fn, /payment\.captured/);
  assert.match(fn, /record_delivery_payment/);
  assert.doesNotMatch(storefront, /RAZORPAY_KEY_SECRET|SUPABASE_SERVICE_ROLE_KEY/);
});

test("payment verification independently fetches captured INR payment and exact amount", async () => {
  const fn = await read("supabase/functions/direct-order-payments/index.ts");
  assert.match(fn, /api\.razorpay\.com\/v1\/payments/);
  assert.match(fn, /payment\.status !== "captured"/);
  assert.match(fn, /payment\.currency !== "INR"/);
  assert.match(fn, /Number\(payment\.amount\) !== Number\(attempt\.amount_paise\)/);
});

test("storefront menu and checkout database functions enforce server-side tenant menu rules", async () => {
  const sql = await read("supabase/migrations/202612310183_funtastik_direct_online_ordering.sql");
  assert.match(sql, /where m\.restaurant_id=r\.id and m\.is_available/);
  assert.match(sql, /where z\.restaurant_id=r\.id and z\.is_active/);
  assert.match(sql, /hashtextextended/);
  assert.match(sql, /tax_rate_basis_points/);
  assert.match(sql, /menu_option_groups/);
});

test("order and payment ledgers are tenant-scoped and unique", async () => {
  const sql = await read("supabase/migrations/202612310183_funtastik_direct_online_ordering.sql");
  assert.match(sql, /delivery_orders_direct_idempotency_uidx/);
  assert.match(sql, /unique\(restaurant_id,idempotency_key\)/);
  assert.match(sql, /foreign key\(restaurant_id,delivery_order_id\)/);
  assert.match(sql, /alter table public\.direct_order_payment_attempts enable row level security/);
});

test("customer-facing pages contain no Supabase service-role or provider secret", async () => {
  const [page, js, tracking] = await Promise.all([
    read("BalajiProduct/direct-order.html"),
    read("BalajiProduct/direct-ordering.js"),
    read("BalajiProduct/direct-order-tracking.js"),
  ]);
  for (const content of [page, js, tracking]) {
    assert.doesNotMatch(content, /SUPABASE_SERVICE_ROLE_KEY|RAZORPAY_KEY_SECRET|RAZORPAY_WEBHOOK_SECRET/);
  }
});

test("customer cancellation and refund require the private tracking token", async () => {
  const [tracking, sql, fn] = await Promise.all([
    read("BalajiProduct/direct-order-tracking.js"),
    read("supabase/migrations/202612310183_funtastik_direct_online_ordering.sql"),
    read("supabase/functions/direct-order-payments/index.ts"),
  ]);
  assert.match(tracking, /cancel_direct_order_by_token/);
  assert.match(tracking, /action:"refund",tracking_token:token/);
  assert.match(sql, /get_direct_order_refund_context/);
  assert.match(fn, /action === "refund"/);
  assert.match(fn, /record_delivery_refund/);
});

test("KOT customization projection and inventory consumption are part of delivery completion", async () => {
  const sql = await read("supabase/migrations/202612310183_funtastik_direct_online_ordering.sql");
  assert.match(sql, /direct_delivery_customization_pos_projection/);
  assert.match(sql, /consume_direct_order_inventory_on_delivery/);
  assert.match(sql, /direct_order_inventory_movements/);
  assert.match(sql, /recipe_components/);
});

test("customer tracking refreshes status and supports opt-in browser notifications", async () => {
  const js = await read("BalajiProduct/direct-order-tracking.js");
  assert.match(js, /setInterval\(\(\)=>load\(\)/);
  assert.match(js, /Notification\.requestPermission/);
});
