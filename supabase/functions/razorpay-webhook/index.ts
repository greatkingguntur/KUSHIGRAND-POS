const hex = (bytes: ArrayBuffer) => Array.from(new Uint8Array(bytes), b => b.toString(16).padStart(2, "0")).join("");
const hmac = async (secret: string, bytes: Uint8Array) => {
  const key = await crypto.subtle.importKey("raw", new TextEncoder().encode(secret), { name: "HMAC", hash: "SHA-256" }, false, ["sign"]);
  return hex(await crypto.subtle.sign("HMAC", key, bytes));
};
const equal = (a: string, b: string) => {
  if (a.length !== b.length) return false;
  let diff = 0; for (let i = 0; i < a.length; i++) diff |= a.charCodeAt(i) ^ b.charCodeAt(i);
  return diff === 0;
};

Deno.serve(async (request: Request) => {
  if (request.method !== "POST") return new Response("method_not_allowed", { status: 405 });
  const secret = Deno.env.get("RAZORPAY_WEBHOOK_SECRET");
  const url = Deno.env.get("SUPABASE_URL"), service = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY");
  if (!secret || !url || !service) return new Response("not_configured", { status: 503 });
  const raw = new Uint8Array(await request.arrayBuffer());
  if (raw.length > 1024 * 1024) return new Response("too_large", { status: 413 });
  const signature = request.headers.get("x-razorpay-signature") ?? "";
  const expected = await hmac(secret, raw);
  if (!equal(expected, signature.toLowerCase())) return new Response("invalid_signature", { status: 401 });
  let event: Record<string, unknown>;
  try { event = JSON.parse(new TextDecoder().decode(raw)); } catch { return new Response("invalid_json", { status: 400 }); }
  const eventId = request.headers.get("x-razorpay-event-id");
  if (!eventId || eventId.length > 128 || typeof event.event !== "string") return new Response("invalid_event", { status: 400 });

  const { createClient } = await import("https://esm.sh/@supabase/supabase-js@2");
  const admin = createClient(url, service, { auth: { persistSession: false, autoRefreshToken: false } });
  const { error } = await admin.from("razorpay_webhook_events").insert({
    event_id: eventId, event_type: event.event, payload: event,
  });
  if (error && error.code !== "23505") {
    return new Response("persist_failed", { status: 500 });
  }
  // A duplicate delivery is reprocessed below as well. If a prior attempt
  // persisted the event but failed during reconciliation, retry can recover it.
  // Only a signature-verified payment.captured event can mark an intent
  // captured. Match the provider order, payment amount and INR currency.
  if (event.event === "payment.captured") {
    const payload = event.payload as Record<string, unknown> | undefined;
    const paymentBox = payload?.payment as Record<string, unknown> | undefined;
    const payment = paymentBox?.entity as Record<string, unknown> | undefined;
    if (payment && typeof payment.order_id === "string" &&
        typeof payment.id === "string" && Number.isSafeInteger(payment.amount) &&
        payment.currency === "INR" && payment.status === "captured") {
      const { data: intent } = await admin.from("razorpay_payment_intents").select("id,amount_paise,status")
        .eq("razorpay_order_id", payment.order_id).maybeSingle();
      if (intent && intent.amount_paise === payment.amount &&
          ["created", "authorized", "captured"].includes(intent.status)) {
        await admin.from("razorpay_payment_intents").update({
          razorpay_payment_id: payment.id, status: "captured", updated_at: new Date().toISOString(),
        }).eq("id", intent.id);
      }
    }
  } else if (event.event === "payment.failed") {
    const payload = event.payload as Record<string, unknown> | undefined;
    const paymentBox = payload?.payment as Record<string, unknown> | undefined;
    const payment = paymentBox?.entity as Record<string, unknown> | undefined;
    if (payment && typeof payment.order_id === "string") {
      await admin.from("razorpay_payment_intents").update({
        status: "failed", failure_code: "razorpay_payment_failed", updated_at: new Date().toISOString(),
      }).eq("razorpay_order_id", payment.order_id).eq("status", "created");
    }
  }
  const { error: markError } = await admin.from("razorpay_webhook_events").update({
    processed_at: new Date().toISOString(), processing_error: null,
  }).eq("event_id", eventId);
  if (markError) return new Response("processing_failed", { status: 500 });
  return new Response("accepted", { status: 200 });
});
