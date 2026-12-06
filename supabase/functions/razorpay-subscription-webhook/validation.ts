export type CapturedPayment = Record<string, unknown> & {
  order_id: string;
  id: string;
  amount: number;
  currency: "INR";
  status: "captured";
};

export function isValidWebhookEventId(value: string | null): value is string {
  return value !== null && value.length > 0 && value.length <= 128;
}

export function isValidCapturedPayment(value: unknown): value is CapturedPayment {
  if (!value || typeof value !== "object" || Array.isArray(value)) return false;
  const payment = value as Record<string, unknown>;
  return typeof payment.order_id === "string" && payment.order_id.length > 0 &&
    typeof payment.id === "string" && payment.id.length > 0 &&
    typeof payment.amount === "number" && Number.isSafeInteger(payment.amount) && payment.amount > 0 &&
    payment.currency === "INR" && payment.status === "captured";
}
