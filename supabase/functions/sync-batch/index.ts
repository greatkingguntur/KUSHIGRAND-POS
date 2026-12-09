import { createClient } from "https://esm.sh/@supabase/supabase-js@2";
import { readBoundedJson } from "./request_body.ts";

const corsHeaders = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type, x-pos-device-token",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
};

const json = (status: number, body: Record<string, unknown>) =>
  new Response(JSON.stringify(body), {
    status,
    headers: { ...corsHeaders, "Content-Type": "application/json" },
  });

Deno.serve(async (request: Request) => {
  if (request.method === "OPTIONS") {
    return new Response("ok", { headers: corsHeaders });
  }
  if (request.method !== "POST") {
    return json(405, { error: "method_not_allowed" });
  }

  const supabaseUrl = Deno.env.get("SUPABASE_URL");
  const serviceRoleKey = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY");
  if (!supabaseUrl || !serviceRoleKey) {
    return json(500, { error: "server_configuration_error" });
  }

  const parsed = await readBoundedJson(request, 256 * 1024);
  if (!parsed.ok) {
    return json(parsed.error === "request_too_large" ? 413 : 400, { error: parsed.error });
  }
  if (!parsed.value || typeof parsed.value !== "object" || Array.isArray(parsed.value)) {
    return json(400, { error: "invalid_batch" });
  }
  const body = parsed.value as Record<string, unknown>;

  const restaurantId = body.restaurant_id;
  const deviceId = body.device_id;
  const operations = body.operations;
  if (typeof restaurantId !== "string" || typeof deviceId !== "string" ||
      !Array.isArray(operations) || operations.length < 1 || operations.length > 50) {
    return json(400, { error: "invalid_batch" });
  }

  const admin = createClient(supabaseUrl, serviceRoleKey, {
    auth: { persistSession: false, autoRefreshToken: false },
  });

  const { data: device, error: deviceError } = await admin
    .from("pos_devices")
    .select("id,status,restaurant_id,registered_by")
    .eq("id", deviceId)
    .eq("restaurant_id", restaurantId)
    .eq("status", "active")
    .maybeSingle();
  if (deviceError || !device) {
    return json(403, { error: "active_device_required" });
  }

  const deviceToken = request.headers.get("x-pos-device-token");
  if (!deviceToken || deviceToken.length < 32 || deviceToken.length > 256) {
    return json(401, { error: "device_credential_required" });
  }
  const tokenHash = Array.from(
    new Uint8Array(await crypto.subtle.digest("SHA-256", new TextEncoder().encode(deviceToken))),
    (byte) => byte.toString(16).padStart(2, "0"),
  ).join("");
  const { data: credentialValid, error: credentialError } = await admin.rpc("verify_pos_device_credential", {
    p_restaurant_id: restaurantId,
    p_device_id: deviceId,
    p_token_hash: tokenHash,
  });
  if (credentialError || credentialValid !== true) {
    return json(401, { error: "invalid_device_credential" });
  }

  // A paired terminal authenticates with its device secret, not a staff or
  // owner login. Attribute the sync to the user who enrolled the device and
  // require that user to remain an active member of this restaurant.
  const actorUserId = device.registered_by;
  if (typeof actorUserId !== "string") {
    return json(403, { error: "device_owner_unavailable" });
  }
  const { data: membership, error: membershipError } = await admin
    .from("restaurant_memberships")
    .select("id")
    .eq("restaurant_id", restaurantId)
    .eq("user_id", actorUserId)
    .eq("status", "active")
    .maybeSingle();
  if (membershipError || !membership) {
    return json(403, { error: "active_device_owner_membership_required" });
  }

  const results: Record<string, unknown>[] = [];
  for (const item of operations) {
    if (!item || typeof item !== "object" || Array.isArray(item)) {
      results.push({ status: "rejected", error: "invalid_operation" });
      continue;
    }
    const op = item as Record<string, unknown>;
    const requiredStrings = ["idempotency_key", "entity_type", "entity_id", "operation"];
    if (requiredStrings.some((key) => typeof op[key] !== "string") ||
        !Number.isInteger(op.schema_version) || !op.payload ||
        typeof op.payload !== "object" || Array.isArray(op.payload)) {
      results.push({ status: "rejected", error: "invalid_operation" });
      continue;
    }
    if (op.operation !== "upsert" && op.operation !== "delete") {
      results.push({
        status: "rejected",
        idempotency_key: op.idempotency_key,
        error: "unsupported_operation",
      });
      continue;
    }
    const payloadBytes = new TextEncoder().encode(JSON.stringify(op.payload)).length;
    if (payloadBytes > 64 * 1024) {
      results.push({ status: "rejected", idempotency_key: op.idempotency_key, error: "payload_too_large" });
      continue;
    }

    const { data, error } = await admin.rpc("ingest_sync_operation", {
      p_actor_user_id: actorUserId,
      p_restaurant_id: restaurantId,
      p_device_id: deviceId,
      p_idempotency_key: op.idempotency_key,
      p_entity_type: op.entity_type,
      p_entity_id: op.entity_id,
      p_operation: op.operation,
      p_schema_version: op.schema_version,
      p_payload: op.payload,
    });
    if (error) {
      results.push({
        status: "rejected",
        idempotency_key: op.idempotency_key,
        error: error.code === "42501" ? "not_authorized" : "invalid_or_conflicting_operation",
      });
    } else {
      results.push({ ...(data as Record<string, unknown>), idempotency_key: op.idempotency_key });
    }
  }

  return json(200, {
    results,
    accepted: results.filter((result) => result.status === "accepted").length,
    duplicates: results.filter((result) => result.status === "duplicate").length,
    rejected: results.filter((result) => result.status === "rejected").length,
  });
});
