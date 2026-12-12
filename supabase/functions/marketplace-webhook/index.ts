// Supabase Edge Function: signed marketplace webhook ingress.
// Vendor-specific payloads must be normalized to the documented adapter envelope below
// once Swiggy/Zomato partner API specifications and credentials are supplied.
import { createClient } from "https://esm.sh/@supabase/supabase-js@2";

const encoder = new TextEncoder();
const hex = (bytes: Uint8Array) => [...bytes].map((b) => b.toString(16).padStart(2, "0")).join("");
async function validSignature(raw: string, supplied: string | null, secret: string) {
  if (!supplied) return false;
  const key = await crypto.subtle.importKey("raw", encoder.encode(secret), { name: "HMAC", hash: "SHA-256" }, false, ["sign"]);
  const digest = new Uint8Array(await crypto.subtle.sign("HMAC", key, encoder.encode(raw)));
  const actual = supplied.replace(/^sha256=/i, "").toLowerCase();
  const expected = hex(digest);
  if (actual.length !== expected.length) return false;
  let diff = 0;
  for (let i = 0; i < actual.length; i++) diff |= actual.charCodeAt(i) ^ expected.charCodeAt(i);
  return diff === 0;
}
const json = (status: number, body: unknown) => new Response(JSON.stringify(body), {
  status, headers: { "content-type": "application/json", "cache-control": "no-store" },
});

Deno.serve(async (req) => {
  if (req.method !== "POST") return json(405, { error: "method_not_allowed" });
  const url = new URL(req.url);
  const provider = url.searchParams.get("provider");
  const connectionId = url.searchParams.get("connection_id");
  if (!["swiggy", "zomato"].includes(provider || "") || !connectionId) {
    return json(400, { error: "provider_and_connection_id_required" });
  }
  const raw = await req.text();
  if (raw.length > 1024 * 1024) return json(413, { error: "payload_too_large" });
  const secret = provider === "swiggy" ? Deno.env.get("SWIGGY_WEBHOOK_SECRET") : Deno.env.get("ZOMATO_WEBHOOK_SECRET");
  if (!secret) return json(503, { error: "provider_webhook_secret_not_configured" });
  if (!await validSignature(raw, req.headers.get("x-marketplace-signature"), secret)) {
    return json(401, { error: "invalid_signature" });
  }
  let body: Record<string, unknown>;
  try { body = JSON.parse(raw); } catch { return json(400, { error: "invalid_json" }); }
  const eventId = String(body.event_id || req.headers.get("x-marketplace-event-id") || "");
  const eventType = String(body.event_type || "");
  if (!eventId || !eventType) return json(400, { error: "event_id_and_event_type_required" });

  const supabase = createClient(Deno.env.get("SUPABASE_URL")!, Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!, {
    auth: { persistSession: false, autoRefreshToken: false },
  });
  const { data: connection, error: connectionError } = await supabase.from("delivery_partner_connections")
    .select("id,restaurant_id,provider_key,connection_status,live_enabled")
    .eq("id", connectionId).eq("provider_key", provider).maybeSingle();
  if (connectionError) return json(500, { error: "connection_lookup_failed" });
  if (!connection || connection.connection_status !== "active" || !connection.live_enabled) {
    return json(409, { error: "marketplace_connection_not_live" });
  }
  const { data: engineConnection, error: engineConnectionError } = await supabase.from("integration_engine_connections")
    .select("id,tenant_kind,tenant_id,connection_status")
    .eq("connection_kind", "delivery_partner").eq("connection_id", connection.id)
    .eq("tenant_kind", "restaurant").eq("tenant_id", connection.restaurant_id).maybeSingle();
  if (engineConnectionError || !engineConnection) return json(500, { error: "shared_integration_connection_missing" });
  const eventVersion = Number(body.event_version || 1);
  if (!Number.isInteger(eventVersion) || eventVersion < 1 || eventVersion > 100) return json(400, { error: "invalid_event_version" });
  const { data: engineEvent, error: engineInboxError } = await supabase.from("integration_engine_inbox")
    .insert({ tenant_kind: "restaurant", tenant_id: connection.restaurant_id, connection_ref: engineConnection.id,
      provider_key: provider, provider_event_id: eventId, event_type: eventType, event_version: eventVersion,
      payload: body, signature_verified: true, status: "processing", attempts: 1 })
    .select("id").maybeSingle();
  if (engineInboxError?.code === "23505") return json(200, { accepted: true, duplicate: true });
  if (engineInboxError || !engineEvent) return json(500, { error: "shared_webhook_inbox_write_failed" });

  const { data: inserted, error: inboxError } = await supabase.from("delivery_marketplace_webhook_events")
    .insert({ restaurant_id: connection.restaurant_id, connection_id: connection.id, provider_event_id: eventId,
      event_type: eventType, payload: body, processing_status: "received" })
    .select("id").maybeSingle();
  if (inboxError?.code === "23505") {
    await supabase.rpc("integration_engine_finish_inbox", { p_event_id: engineEvent.id, p_success: true, p_ignore: true });
    return json(200, { accepted: true, duplicate: true });
  }
  if (inboxError || !inserted) {
    await supabase.rpc("integration_engine_finish_inbox", { p_event_id: engineEvent.id, p_success: false, p_error: "delivery compatibility inbox write failed" });
    return json(500, { error: "webhook_inbox_write_failed" });
  }

  try {
    if (eventType === "order.created") {
      // Canonical adapter envelope. Vendor-specific field mapping is enabled only after partner docs validate it.
      const order = body.order as Record<string, unknown> | undefined;
      if (!order || !Array.isArray(order.items)) throw new Error("normalized_order_payload_required");
      const { data, error } = await supabase.rpc("import_marketplace_delivery_order", {
        p_connection_id: connection.id,
        p_provider_order_id: String(order.provider_order_id || ""),
        p_provider_order_code: order.provider_order_code ? String(order.provider_order_code) : null,
        p_customer_name: String(order.customer_name || "Marketplace customer"),
        p_customer_phone: String(order.customer_phone || "Not provided"),
        p_customer_email: order.customer_email ? String(order.customer_email) : null,
        p_delivery_address: order.delivery_address || {},
        p_items: order.items,
        p_subtotal_paise: Number(order.subtotal_paise),
        p_tax_paise: Number(order.tax_paise || 0),
        p_discount_paise: Number(order.discount_paise || 0),
        p_provider_status: String(order.status || "new"),
        p_provider_payload: body,
      });
      if (error) throw new Error(error.message);
      await supabase.from("delivery_marketplace_webhook_events").update({
        processing_status: "processed", processed_at: new Date().toISOString(), attempt_count: 1,
      }).eq("id", inserted.id);
      await supabase.rpc("integration_engine_finish_inbox", { p_event_id: engineEvent.id, p_success: true });
      await supabase.from("delivery_partner_connections").update({
        last_webhook_at: new Date().toISOString(), last_error: null,
      }).eq("id", connection.id);
      return json(202, { accepted: true, delivery_order_id: data });
    }
    if (eventType === "order.status_updated" || eventType === "order.updated" || eventType === "delivery.status_updated") {
      const order = (body.order && typeof body.order === "object" ? body.order : body) as Record<string, unknown>;
      const providerOrderId = String(order.provider_order_id || order.order_id || "");
      const providerStatus = String(order.status || body.status || "");
      if (!providerOrderId || !providerStatus) throw new Error("provider_order_id_and_status_required");
      const providerUpdatedAtRaw = order.updated_at || order.status_updated_at || body.occurred_at || body.created_at;
      const providerUpdatedAt = providerUpdatedAtRaw ? new Date(String(providerUpdatedAtRaw)).toISOString() : null;
      if (providerUpdatedAtRaw && !providerUpdatedAt) throw new Error("invalid_provider_updated_at");
      const version = Number(body.event_version || body.sequence_number || order.sequence_number || 0);
      if (!Number.isSafeInteger(version) || version < 0) throw new Error("invalid_provider_event_version");
      const { data: result, error } = await supabase.rpc("apply_marketplace_delivery_status_event", {
        p_connection_id: connection.id,
        p_provider_order_id: providerOrderId,
        p_provider_event_version: version,
        p_provider_updated_at: providerUpdatedAt,
        p_provider_status: providerStatus,
        p_provider_event_id: eventId,
        p_metadata: { event_type: eventType, received_at: new Date().toISOString() },
      });
      if (error) throw new Error(error.message);
      await supabase.from("delivery_marketplace_webhook_events").update({
        processing_status: "processed", processed_at: new Date().toISOString(), attempt_count: 1,
        last_error: result?.stale ? "stale_provider_event_ignored" : null,
      }).eq("id", inserted.id);
      await supabase.rpc("integration_engine_finish_inbox", { p_event_id: engineEvent.id, p_success: true });
      await supabase.from("delivery_partner_connections").update({
        last_webhook_at: new Date().toISOString(), last_error: null,
      }).eq("id", connection.id);
      return json(202, { accepted: true, status_applied: Boolean(result?.applied), stale: Boolean(result?.stale) });
    }
    await supabase.from("delivery_marketplace_webhook_events").update({
      processing_status: "ignored", processed_at: new Date().toISOString(), attempt_count: 1,
      last_error: "event_type_not_supported_by_current_adapter",
    }).eq("id", inserted.id);
    await supabase.rpc("integration_engine_finish_inbox", { p_event_id: engineEvent.id, p_success: true, p_ignore: true });
    await supabase.from("delivery_partner_connections").update({ last_webhook_at: new Date().toISOString() })
      .eq("id", connection.id);
    return json(202, { accepted: true, ignored: true });
  } catch (error) {
    const message = error instanceof Error ? error.message : "marketplace_event_processing_failed";
    await supabase.from("delivery_marketplace_webhook_events").update({
      processing_status: "retry", attempt_count: 1, last_error: message.slice(0, 500),
    }).eq("id", inserted.id);
    await supabase.rpc("integration_engine_finish_inbox", { p_event_id: engineEvent.id, p_success: false, p_error: message.slice(0, 500) });
    await supabase.from("delivery_partner_connections").update({
      last_webhook_at: new Date().toISOString(), last_error: message.slice(0, 500),
    }).eq("id", connection.id);
    return json(202, { accepted: true, retry_queued: true });
  }
});
