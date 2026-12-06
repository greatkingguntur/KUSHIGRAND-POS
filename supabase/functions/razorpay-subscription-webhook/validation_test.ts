import { assertEquals } from "https://deno.land/std@0.224.0/assert/mod.ts";
import { isValidCapturedPayment, isValidWebhookEventId } from "./validation.ts";

Deno.test("accepts a complete captured INR payment", () => {
  assertEquals(isValidCapturedPayment({ order_id: "order_1", id: "pay_1", amount: 3900, currency: "INR", status: "captured" }), true);
});

Deno.test("rejects missing identifiers and invalid amounts", () => {
  const valid = { order_id: "order_1", id: "pay_1", amount: 3900, currency: "INR", status: "captured" };
  for (const candidate of [
    { ...valid, order_id: "" }, { ...valid, id: "" }, { ...valid, amount: 0 },
    { ...valid, amount: -1 }, { ...valid, amount: 1.5 }, { ...valid, amount: Number.MAX_SAFE_INTEGER + 1 },
    { ...valid, currency: "USD" }, { ...valid, status: "authorized" }, null, [],
  ]) assertEquals(isValidCapturedPayment(candidate), false);
});

Deno.test("accepts only non-empty provider event IDs up to 128 characters", () => {
  assertEquals(isValidWebhookEventId("evt_1"), true);
  assertEquals(isValidWebhookEventId(""), false);
  assertEquals(isValidWebhookEventId(null), false);
  assertEquals(isValidWebhookEventId("x".repeat(129)), false);
  assertEquals(isValidWebhookEventId("x".repeat(128)), true);
});
