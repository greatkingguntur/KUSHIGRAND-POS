import { createClient } from "https://esm.sh/@supabase/supabase-js@2";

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

  const authorization = request.headers.get("Authorization");
  if (!authorization?.startsWith("Bearer ")) {
    return json(401, { error: "authentication_required" });
  }

  const supabaseUrl = Deno.env.get("SUPABASE_URL");
  const anonKey = Deno.env.get("SUPABASE_ANON_KEY");
  const serviceRoleKey = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY");
  if (!supabaseUrl || !anonKey || !serviceRoleKey) {
    return json(500, { error: "server_configuration_error" });
  }

  const userClient = createClient(supabaseUrl, anonKey, {
    global: { headers: { Authorization: authorization } },
    auth: { persistSession: false, autoRefreshToken: false },
  });
  const { data: userData, error: userError } = await userClient.auth.getUser();
  if (userError || !userData.user) {
    return json(401, { error: "invalid_session" });
  }

  let body: Record<string, unknown>;
  try {
    body = await request.json();
  } catch {
    return json(400, { error: "invalid_json" });
  }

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

  const { data: membership, error: membershipError } = await admin
    .from("restaurant_memberships")
    .select("id")
    .eq("restaurant_id", restaurantId)
    .eq("user_id", userData.user.id)
    .eq("status", "active")
    .maybeSingle();
  if (membershipError || !membership) {
    return json(403, { error: "active_membership_required" });
  }

  const { data: device, error: deviceError } = await admin
    .from("pos_devices")
    .select("id")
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

  const { data, error } = await admin.rpc("read_cloud_changes", {
    p_actor_user_id: userData.user.id,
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
