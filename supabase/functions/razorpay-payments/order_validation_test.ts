import { assertEquals } from "https://deno.land/std@0.224.0/assert/mod.ts";
import { isOpenPaymentOrder } from "./order_validation.ts";

Deno.test("payment order must exist and have an open lifecycle status", () => {
  assertEquals(isOpenPaymentOrder(null), false);
  assertEquals(isOpenPaymentOrder({ id: "", status: "submitted" }), false);
  assertEquals(isOpenPaymentOrder({ id: "order-1", status: "submitted" }), true);
  assertEquals(isOpenPaymentOrder({ id: "order-1", status: "completed" }), false);
  assertEquals(isOpenPaymentOrder({ id: "order-1", status: "cancelled" }), false);
  assertEquals(isOpenPaymentOrder({ id: "order-1", status: "voided" }), false);
});
