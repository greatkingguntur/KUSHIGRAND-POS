import { createClient } from "https://esm.sh/@supabase/supabase-js@2.49.8";

const cors = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
};
const json = (body: unknown, status = 200) =>
  new Response(JSON.stringify(body), { status, headers: { ...cors, "Content-Type": "application/json" } });
const providers = new Set(["booking_com", "expedia", "agoda"]);
const modes = new Set(["mock", "sandbox", "live"]);
const encoder = new TextEncoder();
const toBase64 = (bytes: Uint8Array) => btoa(String.fromCharCode(...bytes));
const fromBase64 = (value: string) => Uint8Array.from(atob(value), c => c.charCodeAt(0));

async function encryptCredentials(value: Record<string, unknown>) {
  const secret = Deno.env.get("INTEGRATION_CREDENTIALS_ENCRYPTION_KEY");
  if (!secret) throw new Error("Credential encryption is not configured on the server.");
  const raw = fromBase64(secret);
  if (raw.length !== 32) throw new Error("Credential encryption key must be a base64-encoded 32-byte key.");
  const key = await crypto.subtle.importKey("raw", raw, "AES-GCM", false, ["encrypt"]);
  const nonce = crypto.getRandomValues(new Uint8Array(12));
  const plaintext = encoder.encode(JSON.stringify(value));
  const encrypted = await crypto.subtle.encrypt({ name: "AES-GCM", iv: nonce }, key, plaintext);
  return { ciphertext: toBase64(new Uint8Array(encrypted)), nonce: toBase64(nonce), key_version: "v1" };
}

Deno.serve(async req => {
  if (req.method === "OPTIONS") return new Response("ok", { headers: cors });
  if (req.method !== "POST") return json({ error: "Method not allowed." }, 405);
  const url = Deno.env.get("SUPABASE_URL");
  const anonKey = Deno.env.get("SUPABASE_ANON_KEY");
  const serviceKey = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY");
  if (!url || !anonKey || !serviceKey) return json({ error: "Server configuration is incomplete." }, 500);
  const authorization = req.headers.get("Authorization") || "";
  if (!authorization.startsWith("Bearer ")) return json({ error: "Authentication required." }, 401);

  const userClient = createClient(url, anonKey, { global: { headers: { Authorization: authorization } }, auth: { persistSession: false } });
  const { data: authData, error: authError } = await userClient.auth.getUser();
  if (authError || !authData.user) return json({ error: "Authentication required." }, 401);

  let body: Record<string, unknown>;
  try { body = await req.json(); } catch { return json({ error: "Invalid JSON body." }, 400); }
  const restaurantId = String(body.restaurant_id || "");
  const action = String(body.action || "");
  if (!/^[0-9a-f-]{36}$/i.test(restaurantId)) return json({ error: "A valid restaurant is required." }, 400);

  const admin = createClient(url, serviceKey, { auth: { persistSession: false } });
  const { data: property, error: propertyError } = await admin.from("hotel_properties")
    .select("id,display_name").eq("restaurant_id", restaurantId).eq("is_active", true).maybeSingle();
  if (propertyError || !property) return json({ error: "Hotel property not found for this restaurant." }, 404);
  const { data: allowed, error: permissionError } = await userClient.rpc("has_hotel_admin_access", { p_hotel_id: property.id });
  if (permissionError || allowed !== true) return json({ error: "Only an active hotel owner or manager can manage channel connections." }, 403);

  const log = async (provider: string, connectionId: string | null, eventType: string, status: string, message: string, details: Record<string, unknown> = {}) => {
    await admin.from("integration_sync_logs").insert({
      hotel_id: property.id, connection_id: connectionId, provider, event_type: eventType,
      status, message, details, actor_user_id: authData.user.id,
    });
  };

  try {
    if (action === "list") {
      const [connections, mappings, logs] = await Promise.all([
        admin.from("hotel_channel_connections").select("id,provider,connection_mode,external_property_id,status,last_error,last_tested_at,metadata,created_at,updated_at").eq("hotel_id", property.id).order("provider"),
        admin.from("hotel_channel_room_mappings").select("id,connection_id,room_type_id,external_room_type_id,external_room_type_name,updated_at").eq("hotel_id", property.id),
        admin.from("integration_sync_logs").select("id,connection_id,provider,event_type,status,message,created_at").eq("hotel_id", property.id).order("created_at", { ascending: false }).limit(50),
      ]);
      if (connections.error) throw connections.error;
      if (mappings.error) throw mappings.error;
      if (logs.error) throw logs.error;
      const { data: roomTypes, error: roomError } = await admin.from("hotel_room_types").select("id,name,code").eq("hotel_id", property.id).eq("is_active", true).order("name");
      if (roomError) throw roomError;
      return json({ property, connections: connections.data || [], mappings: mappings.data || [], logs: logs.data || [], room_types: roomTypes || [] });
    }

    if (action === "save_connection") {
      const provider = String(body.provider || "");
      const mode = String(body.connection_mode || "mock");
      if (!providers.has(provider) || !modes.has(mode)) return json({ error: "Unsupported provider or connection mode." }, 400);
      const connectionId = typeof body.connection_id === "string" ? body.connection_id : null;
      const encryptedCredentials = body.credentials && typeof body.credentials === "object" && !Array.isArray(body.credentials)
        ? await encryptCredentials(body.credentials as Record<string, unknown>) : null;
      const values = {
        hotel_id: property.id, provider, connection_mode: mode,
        external_property_id: String(body.external_property_id || "").trim() || null,
        status: "pending", last_error: null, created_by: authData.user.id, updated_at: new Date().toISOString(),
      };
      let saved;
      if (connectionId) {
        const { data: existing } = await admin.from("hotel_channel_connections").select("id").eq("id", connectionId).eq("hotel_id", property.id).maybeSingle();
        if (!existing) return json({ error: "Channel connection not found." }, 404);
        const { data, error } = await admin.from("hotel_channel_connections").update(values).eq("id", connectionId).eq("hotel_id", property.id).select("id,provider,connection_mode,external_property_id,status,last_error,last_tested_at").single();
        if (error) throw error; saved = data;
      } else {
        const { data, error } = await admin.from("hotel_channel_connections").upsert(values, { onConflict: "hotel_id,provider" }).select("id,provider,connection_mode,external_property_id,status,last_error,last_tested_at").single();
        if (error) throw error; saved = data;
      }
      if (encryptedCredentials) {
        const { error } = await admin.from("integration_credentials").upsert({
          hotel_id: property.id, connection_id: saved.id, ...encryptedCredentials, updated_at: new Date().toISOString(),
        }, { onConflict: "connection_id" });
        if (error) throw error;
      }
      await log(provider, saved.id, "connection_saved", "pending", "Channel connection settings saved.");
      return json({ connection: saved });
    }

    if (action === "save_mapping") {
      const connectionId = String(body.connection_id || "");
      const roomTypeId = String(body.room_type_id || "");
      const externalId = String(body.external_room_type_id || "").trim();
      if (!connectionId || !roomTypeId || !externalId) return json({ error: "Choose a connection, Funtastik room type and external room type ID." }, 400);
      const [{ data: connection }, { data: roomType }] = await Promise.all([
        admin.from("hotel_channel_connections").select("id,provider").eq("id", connectionId).eq("hotel_id", property.id).maybeSingle(),
        admin.from("hotel_room_types").select("id").eq("id", roomTypeId).eq("hotel_id", property.id).maybeSingle(),
      ]);
      if (!connection || !roomType) return json({ error: "The selected channel or room type does not belong to this hotel." }, 403);
      const { data, error } = await admin.from("hotel_channel_room_mappings").upsert({
        hotel_id: property.id, connection_id: connectionId, room_type_id: roomTypeId,
        external_room_type_id: externalId, external_room_type_name: String(body.external_room_type_name || "").trim() || null,
        updated_at: new Date().toISOString(),
      }, { onConflict: "connection_id,room_type_id" }).select("id,connection_id,room_type_id,external_room_type_id,external_room_type_name").single();
      if (error) throw error;
      await log(connection.provider, connectionId, "room_mapping_saved", "success", "Room type mapping saved.");
      return json({ mapping: data });
    }

    if (action === "test_connection" || action === "reconnect") {
      const connectionId = String(body.connection_id || "");
      const { data: connection, error } = await admin.from("hotel_channel_connections")
        .select("id,provider,connection_mode").eq("id", connectionId).eq("hotel_id", property.id).maybeSingle();
      if (error) throw error;
      if (!connection) return json({ error: "Channel connection not found." }, 404);
      if (action === "reconnect") {
        const { data, error: updateError } = await admin.from("hotel_channel_connections").update({
          status: "pending", last_error: null, updated_at: new Date().toISOString(),
        }).eq("id", connectionId).select("id,status").single();
        if (updateError) throw updateError;
        await log(connection.provider, connectionId, "reconnect_requested", "pending", "Reconnect requested. Provider handshake will run when the authorized adapter is enabled.");
        return json({ connection: data, message: "Reconnect queued. This connection is not represented as live." });
      }
      if (connection.connection_mode !== "mock") {
        const reason = "Live provider handshakes are not enabled in HCM-PR1. Configure provider authorization and sandbox adapters in the provider integration phase.";
        await admin.from("hotel_channel_connections").update({ status: "pending", last_error: reason, last_tested_at: new Date().toISOString() }).eq("id", connectionId);
        await log(connection.provider, connectionId, "connection_test", "warning", reason);
        return json({ connection: { id: connectionId, status: "pending", last_error: reason }, message: reason });
      }
      const { data, error: updateError } = await admin.from("hotel_channel_connections").update({
        status: "connected", last_error: null, last_tested_at: new Date().toISOString(), updated_at: new Date().toISOString(),
      }).eq("id", connectionId).select("id,status,last_error,last_tested_at,connection_mode").single();
      if (updateError) throw updateError;
      await log(connection.provider, connectionId, "mock_connection_test", "success", "Mock provider handshake passed. This is a test connection, not a live OTA connection.", { adapter: "mock" });
      return json({ connection: data, message: "Mock provider test passed. No live OTA connection was made." });
    }

    return json({ error: "Unsupported action." }, 400);
  } catch (error) {
    const message = error instanceof Error ? error.message : "Channel Manager request failed.";
    return json({ error: message }, 400);
  }
});
