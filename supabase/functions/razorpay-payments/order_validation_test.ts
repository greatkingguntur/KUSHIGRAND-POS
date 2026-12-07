import { isOpenPaymentOrder } from "./order_validation.ts";

Deno.test("payment order must exist and have an open lifecycle status", () => {
  const cases: Array<[unknown, boolean]> = [
    [null, false],
    [{ id: "", status: "submitted" }, false],
    [{ id: "order-1", status: "submitted" }, true],
    [{ id: "order-1", status: "completed" }, false],
    [{ id: "order-1", status: "cancelled" }, false],
    [{ id: "order-1", status: "voided" }, false],
  ];
  for (const [order, expected] of cases) {
    if (isOpenPaymentOrder(order as { id?: unknown; status?: unknown } | null) !== expected) {
      throw new Error("Unexpected payment order lifecycle decision.");
    }
  }
});
