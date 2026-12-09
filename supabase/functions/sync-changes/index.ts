import { createClient } from "https://esm.sh/@supabase/supabase-js@2";
import { readBoundedJson } from "../sync-batch/request_body.ts";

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

  // Feed requests contain only identifiers and pagination values. Enforce a
  // small streamed-body limit so missing Content-Length cannot cause unbounded
  // buffering before authentication.
  const parsed = await readBoundedJson(request, 16 * 1024);
  if (!parsed.ok) {
    return json(parsed.error === "request_too_large" ? 413 : 400, { error: parsed.error });
  }
  if (!parsed.value || typeof parsed.value !== "object" || Array.isArray(parsed.value)) {
    return json(400, { error: "invalid_feed_request" });
  }
  const body = parsed.value as Record<string, unknown>;

  const restaurantId = body.restaurant_id;
  const deviceId = body.device_id;
  const cursor = body.after_sequence_id ?? 0;
  const limit = body.limit ?? 100;
  if (typeof restaurantId !== "string" || typeof deviceId !== "string" ||
      typeof cursor !== "number" || !Number.isSafeInteger(cursor) || cursor < 0 ||
      typeof limit !== "number" || !Number.isInteger(limit) || limit < 1 || limit > 200) {
    return json(400, { error: "invalid_feed_request" });
  }

  const admin = createClient(supabaseUrl, serviceRoleKey, {
    auth: { persistSession: false, autoRefreshToken: false },
  });

  const { data: device, error: deviceError } = await admin
    .from("pos_devices")
    .select("id,registered_by")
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

  const { data, error } = await admin.rpc("read_cloud_changes", {
    p_actor_user_id: actorUserId,
    p_restaurant_id: restaurantId,
    p_device_id: deviceId,
    p_after_sequence_id: cursor,
    p_limit: limit,
  });
  if (error) {
    return json(error.code === "42501" ? 403 : 400, {
      error: error.code === "42501" ? "not_authorized" : "change_feed_request_failed",
    });
  }

  return json(200, data as Record<string, unknown>);
});
