import { createClient } from "https://esm.sh/@supabase/supabase-js@2";
import { isPaymentTerminalRole } from "./authorization.ts";
import { resolveRazorpayMode } from "./config.ts";
import { isOpenPaymentOrder } from "./order_validation.ts";
import { readBoundedJson } from "../sync-batch/request_body.ts";

const cors = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type, x-pos-device-token",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
};
const json = (status: number, body: Record<string, unknown>) =>
  new Response(JSON.stringify(body), { status, headers: { ...cors, "Content-Type": "application/json" } });
const hex = (bytes: ArrayBuffer) => Array.from(new Uint8Array(bytes), b => b.toString(16).padStart(2, "0")).join("");
const hmac = async (secret: string, message: string) => {
  const key = await crypto.subtle.importKey("raw", new TextEncoder().encode(secret), { name: "HMAC", hash: "SHA-256" }, false, ["sign"]);
  return hex(await crypto.subtle.sign("HMAC", key, new TextEncoder().encode(message)));
};
const safeEqual = (a: string, b: string) => {
  if (a.length !== b.length) return false;
  let diff = 0;
  for (let i = 0; i < a.length; i++) diff |= a.charCodeAt(i) ^ b.charCodeAt(i);
  return diff === 0;
};

async function authenticate(request: Request, admin: ReturnType<typeof createClient>, restaurantId: string, deviceId: string) {
  const token = request.headers.get("x-pos-device-token") ?? "";
  if (token.length < 32 || token.length > 256) return false;
  const hash = hex(await crypto.subtle.digest("SHA-256", new TextEncoder().encode(token)));
  const { data, error } = await admin.rpc("verify_pos_device_credential", {
    p_restaurant_id: restaurantId, p_device_id: deviceId, p_token_hash: hash,
  });
  if (error || data !== true) return false;
  const { data: device } = await admin.from("pos_devices").select("id,status,registered_by,app_role")
    .eq("id", deviceId).eq("restaurant_id", restaurantId).eq("status", "active").maybeSingle();
  if (!device?.registered_by) return false;
  const { data: member } = await admin.from("restaurant_memberships").select("id")
    .eq("restaurant_id", restaurantId).eq("user_id", device.registered_by).eq("status", "active").maybeSingle();
  if (!member) return false;
  const { data: entitled, error: entitlementError } = await admin.rpc("restaurant_has_app_entitlement", {
    p_restaurant_id: restaurantId, p_app_role: device.app_role,
  });
  return !entitlementError && entitled === true;
}

Deno.serve(async (request: Request) => {
  if (request.method === "OPTIONS") return new Response("ok", { headers: cors });
  if (request.method !== "POST") return json(405, { error: "method_not_allowed" });
  const url = Deno.env.get("SUPABASE_URL");
  const service = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY");
  const keyId = Deno.env.get("RAZORPAY_KEY_ID");
  const keySecret = Deno.env.get("RAZORPAY_KEY_SECRET");
  const razorpayMode = resolveRazorpayMode(Deno.env.get("RAZORPAY_MODE"), keyId);
  if (!url || !service || !keySecret || !razorpayMode) {
    return json(503, { error: "razorpay_configuration_invalid" });
  }
  const admin = createClient(url, service, { auth: { persistSession: false, autoRefreshToken: false } });
  // Payment commands contain only identifiers, amounts and short metadata.
  // Cap the streamed body to prevent unknown-length requests from being
  // buffered without a bound before credential validation.
  const parsed = await readBoundedJson(request, 16 * 1024);
  if (!parsed.ok) {
    return json(parsed.error === "request_too_large" ? 413 : 400, { error: parsed.error });
  }
  if (!parsed.value || typeof parsed.value !== "object" || Array.isArray(parsed.value)) {
    return json(400, { error: "invalid_payment_request" });
  }
  const body = parsed.value as Record<string, unknown>;

  const restaurantId = body.restaurant_id;
  const deviceId = body.device_id;
  if (typeof restaurantId !== "string" || typeof deviceId !== "string" ||
      !await authenticate(request, admin, restaurantId, deviceId)) {
    return json(401, { error: "active_device_credential_required" });
  }

  const action = body.action;
  // Only Master and Billing terminals may create or verify Razorpay payments.
  // Refund actions have the same restriction at their own action boundary below.
  if (action === "create_order" || action === "verify_payment") {
    const { data: device, error: deviceError } = await admin.from("pos_devices")
      .select("app_role").eq("id", deviceId).eq("restaurant_id", restaurantId)
      .eq("status", "active").maybeSingle();
    if (deviceError || !device || !isPaymentTerminalRole(device.app_role)) {
      return json(403, { error: "billing_terminal_required" });
    }
  }
  if (action === "create_order") {
    const amount = body.amount_paise;
    const localOrderId = body.local_order_id;
    const localBillId = body.local_bill_id;
    const idempotencyKey = body.idempotency_key;
    if (!Number.isSafeInteger(amount) || (amount as number) < 100 ||
        typeof localOrderId !== "string" || localOrderId.trim().length < 1 ||
        (localBillId !== undefined && localBillId !== null && typeof localBillId !== "string") ||
        typeof idempotencyKey !== "string" || !/^[A-Za-z0-9:_-]{16,128}$/.test(idempotencyKey)) {
      return json(400, { error: "invalid_payment_order" });
    }
    const { data: prior } = await admin.from("razorpay_payment_intents").select("*")
      .eq("restaurant_id", restaurantId).eq("device_id", deviceId)
      .eq("idempotency_key", idempotencyKey).maybeSingle();
    if (prior) {
      if (prior.amount_paise !== amount || prior.local_order_id !== localOrderId ||
          prior.local_bill_id !== (localBillId ?? null)) return json(409, { error: "idempotency_conflict" });
      if (prior.status === "captured" && prior.razorpay_order_id && prior.razorpay_payment_id) {
        return json(200, { status: "captured", payment_id: prior.razorpay_payment_id,
          razorpay_order_id: prior.razorpay_order_id, amount_paise: prior.amount_paise,
          local_order_id: prior.local_order_id, local_bill_id: prior.local_bill_id,
          currency: "INR", key_id: keyId, intent_id: prior.id });
      }
      if (prior.razorpay_order_id && prior.status !== "creating") {
        // The app may have been closed after a successful charge but before
        // its callback was verified/persisted locally. Check the remote order
        // before reopening Checkout so a retry cannot charge the customer twice.
        const paymentLookup = await fetch("https://api.razorpay.com/v1/orders/" +
          encodeURIComponent(prior.razorpay_order_id) + "/payments?count=100", {
            headers: { "Authorization": "Basic " + btoa(keyId + ":" + keySecret) },
          });
        const paymentCollection = await paymentLookup.json().catch(() => ({}));
        if (!paymentLookup.ok) return json(502, { error: "payment_recovery_unavailable" });
        if (!Array.isArray(paymentCollection.items) ||
            (typeof paymentCollection.count === "number" &&
              paymentCollection.count > paymentCollection.items.length)) {
          return json(409, { error: "payment_recovery_requires_manual_review" });
        }
        const remotePayments = paymentCollection.items as Record<string, unknown>[];
        const captured = remotePayments.filter((payment) => payment.status === "captured");
        if (captured.length > 1) return json(409, { error: "multiple_captured_payments_require_reconciliation" });
        if (captured.length === 1) {
          const recoveredPayment = captured[0];
          if (recoveredPayment.order_id !== prior.razorpay_order_id ||
              recoveredPayment.amount !== prior.amount_paise || recoveredPayment.currency !== "INR" ||
              typeof recoveredPayment.id !== "string") {
            return json(409, { error: "captured_payment_mismatch_requires_reconciliation" });
          }
          const { error: capturedPersistError } = await admin.from("razorpay_payment_intents").update({
            razorpay_payment_id: recoveredPayment.id, status: "captured",
            updated_at: new Date().toISOString(),
          }).eq("id", prior.id).neq("status", "captured");
          if (capturedPersistError) return json(500, { error: "captured_payment_recovery_persistence_failed" });
          return json(200, { status: "captured", payment_id: recoveredPayment.id,
            razorpay_order_id: prior.razorpay_order_id, amount_paise: prior.amount_paise,
            local_order_id: prior.local_order_id, local_bill_id: prior.local_bill_id,
            currency: "INR", key_id: keyId, intent_id: prior.id });
        }
        if (remotePayments.some((payment) => payment.status === "authorized")) {
          return json(409, { error: "payment_authorization_pending" });
        }
        return json(200, { razorpay_order_id: prior.razorpay_order_id, amount_paise: prior.amount_paise,
          currency: "INR", key_id: keyId, intent_id: prior.id });
      }

      // A previous request may have created the Razorpay order but lost the
      // response or failed while persisting its ID. The intent UUID is the
      // Razorpay receipt, so recover the exact remote order before retrying.
      const lookup = await fetch("https://api.razorpay.com/v1/orders?" +
        new URLSearchParams({ receipt: prior.id, count: "100" }).toString(), {
          headers: { "Authorization": "Basic " + btoa(keyId + ":" + keySecret) },
        });
      const collection = await lookup.json().catch(() => ({}));
      const matches = Array.isArray(collection.items) ? collection.items.filter((item: Record<string, unknown>) =>
        item.receipt === prior.id && item.currency === "INR" &&
        item.amount === prior.amount_paise && typeof item.id === "string") : [];
      if (!lookup.ok) return json(502, { error: "payment_order_recovery_unavailable" });
      if (matches.length > 1) return json(409, { error: "payment_order_recovery_ambiguous" });
      if (matches.length === 1) {
        const recovered = matches[0];
        const { error: recoveryError } = await admin.from("razorpay_payment_intents").update({
          razorpay_order_id: recovered.id, status: "created", updated_at: new Date().toISOString(),
        }).eq("id", prior.id).eq("status", "creating");
        if (recoveryError) return json(500, { error: "payment_order_recovery_persistence_failed" });
        return json(200, { razorpay_order_id: recovered.id, amount_paise: prior.amount_paise,
          currency: "INR", key_id: keyId, intent_id: prior.id });
      }
      return json(409, { error: "payment_order_creation_in_progress" });
    }
    const { data: paymentOrder, error: paymentOrderError } = await admin.from("restaurant_orders")
      .select("id,status").eq("id", localOrderId).eq("restaurant_id", restaurantId).maybeSingle();
    if (paymentOrderError) return json(500, { error: "payment_order_validation_failed" });
    if (!paymentOrder) return json(404, { error: "restaurant_order_not_found" });
    if (!isOpenPaymentOrder(paymentOrder)) {
      return json(409, { error: "restaurant_order_not_open_for_payment" });
    }

    const { data: intent, error: insertError } = await admin.from("razorpay_payment_intents").insert({
      restaurant_id: restaurantId, device_id: deviceId, local_order_id: localOrderId,
      local_bill_id: localBillId ?? null, idempotency_key: idempotencyKey, amount_paise: amount,
    }).select("id").single();
    if (insertError || !intent) return json(500, { error: "payment_intent_reservation_failed" });

    const response = await fetch("https://api.razorpay.com/v1/orders", {
      method: "POST",
      headers: {
        "Authorization": "Basic " + btoa(keyId + ":" + keySecret),
        "Content-Type": "application/json",
      },
      body: JSON.stringify({ amount, currency: "INR", receipt: intent.id, notes: {
        restaurant_id: restaurantId, local_order_id: localOrderId, local_bill_id: localBillId ?? "",
      }}),
    });
    const result = await response.json().catch(() => ({}));
    if (!response.ok || typeof result.id !== "string") {
      await admin.from("razorpay_payment_intents").update({ status: "failed", failure_code: "razorpay_order_create_failed" }).eq("id", intent.id);
      return json(502, { error: "razorpay_order_creation_failed" });
    }
    const { error: orderPersistError } = await admin.from("razorpay_payment_intents").update({
      razorpay_order_id: result.id, status: "created", updated_at: new Date().toISOString(),
    }).eq("id", intent.id);
    if (orderPersistError) {
      return json(500, { error: "razorpay_order_persistence_failed", razorpay_order_id: result.id });
    }
    return json(200, { intent_id: intent.id, razorpay_order_id: result.id,
      amount_paise: amount, currency: "INR", key_id: keyId });
  }

  if (action === "list_refunds") {
    const { data: device } = await admin.from("pos_devices").select("app_role")
      .eq("id", deviceId).eq("restaurant_id", restaurantId).maybeSingle();
    if (!device || !["master", "billing"].includes(device.app_role)) {
      return json(403, { error: "billing_terminal_required" });
    }
    const intentId = body.intent_id;
    if (typeof intentId !== "string" || !/^[0-9a-f]{8}-[0-9a-f]{4}-[1-8][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/i.test(intentId)) {
      return json(400, { error: "invalid_payment_intent" });
    }
    const { data: intent, error: intentError } = await admin.from("razorpay_payment_intents")
      .select("id").eq("id", intentId).eq("restaurant_id", restaurantId)
      .eq("device_id", deviceId).maybeSingle();
    if (intentError || !intent) return json(404, { error: "payment_intent_not_found" });
    const { data: refunds, error: refundError } = await admin.from("razorpay_refunds")
      .select("id,razorpay_refund_id,idempotency_key,amount_paise,reason,status,created_at,updated_at")
      .eq("payment_intent_id", intentId).eq("restaurant_id", restaurantId)
      .eq("device_id", deviceId).order("created_at", { ascending: true });
    if (refundError) return json(500, { error: "refund_status_lookup_failed" });
    return json(200, { refunds: refunds ?? [] });
  }

  if (action === "refund_payment") {
    const { data: device } = await admin.from("pos_devices").select("app_role")
      .eq("id", deviceId).eq("restaurant_id", restaurantId).maybeSingle();
    if (!device || !["master", "billing"].includes(device.app_role)) {
      return json(403, { error: "billing_terminal_required" });
    }
    const intentId = body.intent_id;
    const amount = body.amount_paise;
    const idempotencyKey = body.idempotency_key;
    const reason = body.reason;
    if (typeof intentId !== "string" || !Number.isSafeInteger(amount) ||
        (amount as number) < 100 || typeof idempotencyKey !== "string" ||
        !/^[A-Za-z0-9_-]{10,128}$/.test(idempotencyKey) ||
        typeof reason !== "string" || reason.trim().length < 1 || reason.trim().length > 500) {
      return json(400, { error: "invalid_refund_request" });
    }
    const { data: reservation, error: reserveError } = await admin.rpc("reserve_razorpay_refund", {
      p_intent_id: intentId, p_restaurant_id: restaurantId, p_device_id: deviceId,
      p_amount_paise: amount, p_idempotency_key: idempotencyKey, p_reason: reason.trim(),
    });
    if (reserveError || !reservation || typeof reservation.id !== "string") {
      const message = reserveError?.message ?? "";
      if (message.includes("refund_exceeds_remaining_balance")) return json(409, { error: "refund_exceeds_remaining_balance" });
      if (message.includes("payment_not_captured")) return json(409, { error: "payment_not_captured" });
      if (message.includes("idempotency_conflict")) return json(409, { error: "refund_idempotency_conflict" });
      if (message.includes("payment_intent_not_found")) return json(404, { error: "payment_intent_not_found" });
      return json(400, { error: "refund_reservation_failed" });
    }
    if (reservation.status === "processed" && typeof reservation.razorpay_refund_id === "string") {
      return json(200, { status: "processed", refund_id: reservation.razorpay_refund_id,
        refund_record_id: reservation.id, amount_paise: reservation.amount_paise });
    }
    const providerResponse = await fetch(
      "https://api.razorpay.com/v1/payments/" + encodeURIComponent(reservation.razorpay_payment_id) + "/refund",
      {
        method: "POST",
        headers: {
          "Authorization": "Basic " + btoa(keyId + ":" + keySecret),
          "Content-Type": "application/json",
          "X-Refund-Idempotency": idempotencyKey,
        },
        body: JSON.stringify({ amount: reservation.amount_paise, receipt: reservation.id,
          notes: { restaurant_id: restaurantId, payment_intent_id: intentId, reason: reason.trim() } }),
      },
    );
    const providerRefund = await providerResponse.json().catch(() => ({}));
    if (!providerResponse.ok || typeof providerRefund.id !== "string" ||
        providerRefund.payment_id !== reservation.razorpay_payment_id ||
        providerRefund.amount !== reservation.amount_paise ||
        !["pending", "processed", "failed"].includes(providerRefund.status)) {
      // Keep ambiguous network/409 outcomes reserved as pending. Retrying with
      // the same key and identical body is safe at Razorpay; releasing this
      // amount here could allow a second refund while the first is in flight.
      const ambiguous = providerResponse.status === 409 || providerResponse.status >= 500;
      await admin.from("razorpay_refunds").update({
        status: ambiguous ? "pending" : "failed",
        failure_code: ambiguous ? "provider_response_ambiguous" : "provider_refund_rejected",
        updated_at: new Date().toISOString(),
      }).eq("id", reservation.id).in("status", ["creating", "pending"]);
      return json(ambiguous ? 202 : 502, {
        error: ambiguous ? "refund_pending_reconciliation" : "razorpay_refund_failed",
        refund_record_id: reservation.id,
      });
    }
    const { error: persistError } = await admin.from("razorpay_refunds").update({
      razorpay_refund_id: providerRefund.id,
      status: providerRefund.status,
      failure_code: providerRefund.status === "failed" ? "razorpay_refund_failed" : null,
      updated_at: new Date().toISOString(),
    }).eq("id", reservation.id).in("status", ["creating", "pending"]);
    if (persistError) return json(202, { error: "refund_persistence_pending_reconciliation", refund_record_id: reservation.id });
    if (providerRefund.status === "failed") {
      // The provider has returned a definitive terminal outcome. Return it as
      // a successful API response so the POS can persist the failed state and
      // offer an explicit retry with the same idempotency key.
      return json(200, { status: "failed", refund_id: providerRefund.id,
        refund_record_id: reservation.id, amount_paise: providerRefund.amount });
    }
    return json(providerRefund.status === "processed" ? 200 : 202, {
      status: providerRefund.status, refund_id: providerRefund.id,
      refund_record_id: reservation.id, amount_paise: providerRefund.amount,
    });
  }

  if (action === "verify_payment") {
    const intentId = body.intent_id, paymentId = body.razorpay_payment_id, signature = body.razorpay_signature;
    if (typeof intentId !== "string" || typeof paymentId !== "string" ||
        typeof signature !== "string" || !/^[a-f0-9]{64}$/i.test(signature)) {
      return json(400, { error: "invalid_payment_verification" });
    }
    const { data: intent } = await admin.from("razorpay_payment_intents").select("*")
      .eq("id", intentId).eq("restaurant_id", restaurantId).eq("device_id", deviceId).maybeSingle();
    if (!intent?.razorpay_order_id) return json(404, { error: "payment_intent_not_found" });
    if (intent.status === "captured" && intent.razorpay_payment_id === paymentId) {
      return json(200, { status: "captured", payment_id: paymentId, amount_paise: intent.amount_paise,
        local_order_id: intent.local_order_id, local_bill_id: intent.local_bill_id });
    }
    const expected = await hmac(keySecret, intent.razorpay_order_id + "|" + paymentId);
    if (!safeEqual(expected, signature.toLowerCase())) return json(400, { error: "invalid_payment_signature" });
    const response = await fetch("https://api.razorpay.com/v1/payments/" + encodeURIComponent(paymentId), {
      headers: { "Authorization": "Basic " + btoa(keyId + ":" + keySecret) },
    });
    const payment = await response.json().catch(() => ({}));
    if (!response.ok || payment.order_id !== intent.razorpay_order_id ||
        payment.amount !== intent.amount_paise || payment.currency !== "INR" ||
        payment.status !== "captured") {
      return json(409, { error: "payment_not_captured_or_amount_mismatch", payment_status: payment.status ?? "unknown" });
    }
    const { data: updated, error: updateError } = await admin.from("razorpay_payment_intents").update({
      razorpay_payment_id: paymentId, status: "captured", updated_at: new Date().toISOString(),
    }).eq("id", intent.id).in("status", ["created", "authorized"])
      .select("id").maybeSingle();
    if (updateError) return json(500, { error: "payment_confirmation_persistence_failed" });
    if (!updated) {
      const { data: latest } = await admin.from("razorpay_payment_intents")
        .select("razorpay_payment_id,status").eq("id", intent.id).maybeSingle();
      if (latest?.status !== "captured" || latest.razorpay_payment_id !== paymentId) {
        return json(409, { error: "payment_intent_already_settled" });
      }
    }
    return json(200, { status: "captured", payment_id: paymentId, amount_paise: intent.amount_paise,
      local_order_id: intent.local_order_id, local_bill_id: intent.local_bill_id });
  }

  return json(400, { error: "unsupported_action" });
});
