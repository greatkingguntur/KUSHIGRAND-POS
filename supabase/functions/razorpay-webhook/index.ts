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
  if (error) {
    if (error.code === "23505") return new Response("duplicate", { status: 200 });
    return new Response("persist_failed", { status: 500 });
  }
  // Webhooks are durably recorded and deduplicated here. Payment state is
  // confirmed through the authenticated API before a terminal records capture.
  return new Response("accepted", { status: 200 });
});
