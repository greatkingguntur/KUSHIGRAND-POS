import { createClient } from "npm:@supabase/supabase-js@2";

const cors = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type, x-razorpay-signature",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
};
const json = (body: unknown, status = 200) =>
  new Response(JSON.stringify(body), { status, headers: { ...cors, "Content-Type": "application/json" } });

async function hmacHex(secret: string, value: string) {
  const key = await crypto.subtle.importKey("raw", new TextEncoder().encode(secret), { name: "HMAC", hash: "SHA-256" }, false, ["sign"]);
  const bytes = new Uint8Array(await crypto.subtle.sign("HMAC", key, new TextEncoder().encode(value)));
  return Array.from(bytes, (b) => b.toString(16).padStart(2, "0")).join("");
}
function safeEqual(a: string, b: string) {
  if (a.length !== b.length) return false;
  let diff = 0;
  for (let i = 0; i < a.length; i++) diff |= a.charCodeAt(i) ^ b.charCodeAt(i);
  return diff === 0;
}
Deno.serve(async (req) => {
  if (req.method === "OPTIONS") return new Response("ok", { headers: cors });
  if (req.method !== "POST") return json({ error: "method_not_allowed" }, 405);
  const supabaseUrl = Deno.env.get("SUPABASE_URL")!;
  const serviceKey = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!;
  const keyId = Deno.env.get("RAZORPAY_KEY_ID") || "";
  const keySecret = Deno.env.get("RAZORPAY_KEY_SECRET") || "";
  const webhookSecret = Deno.env.get("RAZORPAY_WEBHOOK_SECRET") || "";
  if (!supabaseUrl || !serviceKey || !keyId || !keySecret) return json({ error: "payment_service_not_configured" }, 503);
  const db = createClient(supabaseUrl, serviceKey, { auth: { persistSession: false } });

  try {
    if (req.headers.has("x-razorpay-signature")) {
      if (!webhookSecret) return json({ error: "webhook_secret_not_configured" }, 503);
      const raw = await req.text();
      const expected = await hmacHex(webhookSecret, raw);
      if (!safeEqual(expected, req.headers.get("x-razorpay-signature") || "")) return json({ error: "invalid_webhook_signature" }, 401);
      const event = JSON.parse(raw);
      const payment = event?.payload?.payment?.entity;
      if (event.event === "payment.captured" && payment?.id && payment?.order_id) {
        await verifyAndRecord(db, payment.id, payment.order_id, keyId, keySecret);
      }
      return json({ received: true });
    }

    const body = await req.json();
    if (body.action === "create") {
      const restaurantId = String(body.restaurant_id || "");
      const deliveryOrderId = String(body.delivery_order_id || "");
      const idempotencyKey = String(body.idempotency_key || "");
      if (!restaurantId || !deliveryOrderId || !idempotencyKey || idempotencyKey.length > 120) return json({ error: "invalid_payment_request" }, 400);
      const { data: order, error: orderError } = await db.from("delivery_orders")
        .select("id,restaurant_id,total_paise,payment_method,payment_status,source,customer_idempotency_key")
        .eq("restaurant_id", restaurantId).eq("id", deliveryOrderId).maybeSingle();
      if (orderError || !order || order.source !== "direct" || order.payment_method !== "razorpay") return json({ error: "order_not_found" }, 404);
      if (order.customer_idempotency_key !== idempotencyKey) return json({ error: "order_idempotency_mismatch" }, 403);
      const attemptKey = "direct:" + idempotencyKey;
      const { data: prior } = await db.from("direct_order_payment_attempts").select("provider_order_id,payment_status,amount_paise")
        .eq("restaurant_id", restaurantId).eq("idempotency_key", attemptKey).maybeSingle();
      if (prior?.provider_order_id) return json({ provider_order_id: prior.provider_order_id, amount_paise: prior.amount_paise, key_id: keyId });
      if (prior) return json({ error: "payment_intent_initializing_retry" }, 409);
      const { error: reserveError } = await db.from("direct_order_payment_attempts").insert({
        restaurant_id: restaurantId, delivery_order_id: deliveryOrderId, provider_key: "razorpay",
        idempotency_key: attemptKey, amount_paise: order.total_paise, payment_status: "created",
      });
      if (reserveError) return json({ error: "payment_intent_initializing_retry" }, 409);
      const auth = btoa(keyId + ":" + keySecret);
      const remote = await fetch("https://api.razorpay.com/v1/orders", {
        method: "POST",
        headers: { Authorization: "Basic " + auth, "Content-Type": "application/json" },
        body: JSON.stringify({ amount: order.total_paise, currency: "INR", receipt: deliveryOrderId, notes: { restaurant_id: restaurantId, delivery_order_id: deliveryOrderId } }),
      });
      const created = await remote.json();
      if (!remote.ok || !created.id) {
        await db.from("direct_order_payment_attempts").delete().eq("restaurant_id", restaurantId).eq("idempotency_key", attemptKey);
        return json({ error: "razorpay_order_creation_failed" }, 502);
      }
      const { error: updateError } = await db.from("direct_order_payment_attempts").update({ provider_order_id: created.id, updated_at: new Date().toISOString() })
        .eq("restaurant_id", restaurantId).eq("idempotency_key", attemptKey);
      if (updateError) return json({ error: "payment_intent_persist_failed" }, 500);
      return json({ provider_order_id: created.id, amount_paise: order.total_paise, key_id: keyId });
    }

    if (body.action === "verify") {
      const providerPaymentId = String(body.provider_payment_id || "");
      const providerOrderId = String(body.provider_order_id || "");
      if (!providerPaymentId || !providerOrderId) return json({ error: "invalid_payment_verification" }, 400);
      const result = await verifyAndRecord(db, providerPaymentId, providerOrderId, keyId, keySecret);
      return json(result);
    }

    if (body.action === "refund") {
      const token = String(body.tracking_token || "");
      if (token.length < 48 || token.length > 128) return json({ error: "invalid_tracking_token" }, 400);
      const { data: context, error: contextError } = await db.rpc("get_direct_order_refund_context", { p_tracking_token: token });
      if (contextError || !context?.provider_payment_id) return json({ error: "captured_payment_not_found" }, 404);
      const refundKey = "direct-refund:" + context.provider_payment_id;
      const { data: prior } = await db.from("delivery_payment_refunds").select("id,refund_status,provider_refund_id")
        .eq("restaurant_id", context.restaurant_id).eq("idempotency_key", refundKey).maybeSingle();
      if (prior) return json({ refund_status: prior.refund_status, provider_refund_id: prior.provider_refund_id, already_recorded: true });
      const response = await fetch("https://api.razorpay.com/v1/payments/" + encodeURIComponent(context.provider_payment_id) + "/refund", {
        method: "POST", headers: { Authorization: "Basic " + btoa(keyId + ":" + keySecret), "Content-Type": "application/json" },
        body: JSON.stringify({ amount: context.amount_paise, notes: { delivery_order_id: context.delivery_order_id, source: "funtastik-direct-cancellation" } }),
      });
      const remote = await response.json();
      if (!response.ok || !remote.id) return json({ error: "razorpay_refund_request_failed" }, 502);
      const refundStatus = remote.status === "processed" ? "processed" : remote.status === "failed" ? "failed" : "pending";
      const { data: refundId, error: ledgerError } = await db.rpc("record_delivery_refund", {
        p_restaurant_id: context.restaurant_id,
        p_payment_id: (await db.from("delivery_payments").select("id").eq("restaurant_id", context.restaurant_id)
          .eq("delivery_order_id", context.delivery_order_id).eq("provider_payment_id", context.provider_payment_id).single()).data?.id,
        p_idempotency_key: refundKey, p_amount_paise: context.amount_paise,
        p_reason: "Customer cancellation through Funtastik Direct", p_refund_status: refundStatus, p_provider_refund_id: remote.id,
      });
      if (ledgerError || !refundId) return json({ error: "refund_ledger_write_failed" }, 500);
      if (refundStatus === "processed") {
        await db.from("delivery_orders").update({ payment_status: "refunded", updated_at: new Date().toISOString() })
          .eq("restaurant_id", context.restaurant_id).eq("id", context.delivery_order_id);
      }
      return json({ refund_status: refundStatus, provider_refund_id: remote.id });
    }
    return json({ error: "unsupported_action" }, 400);
  } catch (_error) {
    return json({ error: "payment_processing_failed" }, 500);
  }
});

async function verifyAndRecord(db: ReturnType<typeof createClient>, paymentId: string, orderId: string, keyId: string, keySecret: string) {
  const auth = btoa(keyId + ":" + keySecret);
  const { data: attempt, error: attemptError } = await db.from("direct_order_payment_attempts")
    .select("restaurant_id,delivery_order_id,amount_paise,payment_status")
    .eq("provider_order_id", orderId).maybeSingle();
  if (attemptError || !attempt) throw new Error("payment_attempt_not_found");

  const response = await fetch("https://api.razorpay.com/v1/payments/" + encodeURIComponent(paymentId), {
    headers: { Authorization: "Basic " + auth },
  });
  let payment = await response.json();
  if (!response.ok || payment.order_id !== orderId || payment.currency !== "INR"
    || Number(payment.amount) !== Number(attempt.amount_paise)) {
    throw new Error("payment_details_mismatch");
  }
  // Some Razorpay accounts return an authorized payment before capture. Capture
  // it server-side and only then unlock the restaurant acceptance/KOT workflow.
  if (payment.status === "authorized") {
    const captureResponse = await fetch("https://api.razorpay.com/v1/payments/" + encodeURIComponent(paymentId) + "/capture", {
      method: "POST",
      headers: { Authorization: "Basic " + auth, "Content-Type": "application/json" },
      body: JSON.stringify({ amount: Number(attempt.amount_paise), currency: "INR" }),
    });
    payment = await captureResponse.json();
    if (!captureResponse.ok) throw new Error("payment_capture_failed");
  }
  if (payment.order_id !== orderId || payment.status !== "captured" || payment.currency !== "INR"
    || Number(payment.amount) !== Number(attempt.amount_paise)) {
    throw new Error("payment_not_captured");
  }
  if (attempt.payment_status === "captured") return { verified: true, already_recorded: true };
  const { error: ledgerError } = await db.rpc("record_delivery_payment", {
    p_restaurant_id: attempt.restaurant_id, p_delivery_order_id: attempt.delivery_order_id,
    p_payment_method: "razorpay", p_provider_key: "razorpay",
    p_idempotency_key: "direct-payment:" + paymentId, p_amount_paise: Number(payment.amount),
    p_payment_status: "captured", p_provider_payment_id: paymentId,
    p_failure_code: null, p_failure_message: null, p_metadata: { source: "direct-online-checkout" },
  });
  if (ledgerError) throw new Error("payment_ledger_write_failed");
  const { error: updateError } = await db.from("direct_order_payment_attempts").update({
    provider_payment_id: paymentId, payment_status: "captured", updated_at: new Date().toISOString(),
  }).eq("restaurant_id", attempt.restaurant_id).eq("provider_order_id", orderId);
  if (updateError) throw new Error("payment_attempt_update_failed");
  const { error: orderError } = await db.from("delivery_orders").update({ payment_status: "captured", updated_at: new Date().toISOString() })
    .eq("restaurant_id", attempt.restaurant_id).eq("id", attempt.delivery_order_id);
  if (orderError) throw new Error("delivery_order_payment_update_failed");
  return { verified: true, payment_status: "captured" };
}
