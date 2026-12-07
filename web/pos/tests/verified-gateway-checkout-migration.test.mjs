import test from "node:test";
import assert from "node:assert/strict";
import { readFile } from "node:fs/promises";

const migration = await readFile(new URL("../../../supabase/migrations/202612070002_web_pos_verified_gateway_checkout.sql", import.meta.url), "utf8");

test("online checkout requires a single captured Razorpay intent bound to this restaurant, bill and amount", () => {
  assert.match(migration, /count\(\*\) filter \(where value->>'method' in \('upi','card'\)\)/);
  assert.match(migration, /v_online_count>1/);
  assert.match(migration, /restaurant_id=p_restaurant_id/);
  assert.match(migration, /local_order_id=p_order_id::text/);
  assert.match(migration, /amount_paise=v_amount/);
  assert.match(migration, /status='captured'/);
  assert.match(migration, /razorpay_payment_id is not null/);
  assert.match(migration, /already been applied to a bill/);
});

test("cash and other offline tenders do not require a gateway intent", () => {
  assert.match(migration, /if v_method in \('upi','card'\) then/);
  assert.match(migration, /'cash','upi','card','other'/);
});
