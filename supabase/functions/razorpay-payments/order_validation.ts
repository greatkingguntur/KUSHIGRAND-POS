export function isOpenPaymentOrder(order: { id?: unknown; status?: unknown } | null | undefined): boolean {
  return Boolean(order && typeof order.id === "string" && order.id.length > 0 &&
    !["completed", "cancelled", "voided"].includes(String(order.status)));
}
