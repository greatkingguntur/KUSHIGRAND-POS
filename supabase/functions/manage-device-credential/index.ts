import { createClient } from "https://esm.sh/@supabase/supabase-js@2";
import { readBoundedJson } from "../sync-batch/request_body.ts";

const cors = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
};
const reply = (status: number, body: Record<string, unknown>) =>
  new Response(JSON.stringify(body), { status, headers: { ...cors, "Content-Type": "application/json" } });

const hex = (bytes: Uint8Array) => Array.from(bytes, (b) => b.toString(16).padStart(2, "0")).join("");
const digest = async (value: string) =>
  hex(new Uint8Array(await crypto.subtle.digest("SHA-256", new TextEncoder().encode(value))));
const newSecret = () => {
  const bytes = new Uint8Array(32);
  crypto.getRandomValues(bytes);
  return hex(bytes);
};

Deno.serve(async (request: Request) => {
  if (request.method === "OPTIONS") return new Response("ok", { headers: cors });
  if (request.method !== "POST") return reply(405, { error: "method_not_allowed" });
  const authorization = request.headers.get("Authorization");
  if (!authorization?.startsWith("Bearer ")) return reply(401, { error: "authentication_required" });
  const url = Deno.env.get("SUPABASE_URL"), anon = Deno.env.get("SUPABASE_ANON_KEY");
  const service = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY");
  if (!url || !anon || !service) return reply(500, { error: "server_configuration_error" });
  const user = createClient(url, anon, { global: { headers: { Authorization: authorization } }, auth: { persistSession: false, autoRefreshToken: false } });
  const { data: authData, error: authError } = await user.auth.getUser();
  if (authError || !authData.user) return reply(401, { error: "invalid_session" });
  const parsed = await readBoundedJson(request, 64 * 1024);
  if (!parsed.ok) {
    return reply(parsed.error === "request_too_large" ? 413 : 400, { error: parsed.error });
  }
  if (!parsed.value || typeof parsed.value !== "object" || Array.isArray(parsed.value)) {
    return reply(400, { error: "invalid_request" });
  }
  const body = parsed.value as Record<string, unknown>;
  const restaurantId = body.restaurant_id, deviceId = body.device_id, action = body.action;
  if (typeof restaurantId !== "string" || (action !== "list" && typeof deviceId !== "string") ||
      !["list", "issue", "rotate", "revoke", "delete"].includes(String(action))) return reply(400, { error: "invalid_request" });

  const admin = createClient(url, service, { auth: { persistSession: false, autoRefreshToken: false } });
  const { data: membership, error: membershipError } = await admin.from("restaurant_memberships")
    .select("role").eq("restaurant_id", restaurantId).eq("user_id", authData.user.id)
    .eq("status", "active").maybeSingle();
  if (membershipError || !membership || !["owner", "manager"].includes(membership.role))
    return reply(403, { error: "owner_or_manager_required" });

  if (action === "list") {
    const { data, error } = await admin.from("pos_devices")
      .select("id,display_name,app_role,platform,status,last_seen_at,created_at")
      .eq("restaurant_id", restaurantId).order("created_at", { ascending: false }).limit(100);
    if (error) return reply(500, { error: "device_list_failed" });
    return reply(200, { devices: data ?? [] });
  }

  const { data: device, error: deviceError } = await admin.from("pos_devices")
    .select("id,status").eq("id", deviceId).eq("restaurant_id", restaurantId).maybeSingle();
  if (deviceError || !device) return reply(404, { error: "device_not_found" });

  if (action === "delete") {
    if (device.status === "revoked") return reply(200, { deleted: true, already_revoked: true });
    const { error: credentialError } = await admin.rpc("revoke_pos_device_credential", {
      p_restaurant_id: restaurantId, p_device_id: deviceId
    });
    if (credentialError) return reply(500, { error: "device_credential_revoke_failed" });
    const { error: updateError } = await admin.from("pos_devices")
      .update({ status: "revoked", updated_at: new Date().toISOString() })
      .eq("id", deviceId).eq("restaurant_id", restaurantId).neq("status", "revoked");
    if (updateError) return reply(500, { error: "device_deactivation_failed" });
    await admin.from("audit_events").insert({
      restaurant_id: restaurantId, actor_user_id: authData.user.id, device_id: deviceId,
      action: "pos_device_revoked", entity_type: "pos_device", entity_id: deviceId,
      details: { previous_status: device.status }
    });
    return reply(200, { deleted: true, status: "revoked" });
  }

  if (action === "revoke") {
    const { data, error } = await admin.rpc("revoke_pos_device_credential", { p_restaurant_id: restaurantId, p_device_id: deviceId });
    if (error) return reply(400, { error: "credential_revoke_failed" });
    return reply(200, { revoked: data === true });
  }
  if (device.status !== "active") return reply(409, { error: "device_must_be_active" });

  const token = newSecret();
  const tokenHash = await digest(token);
  const { data: version, error } = await admin.rpc("set_pos_device_credential", {
    p_restaurant_id: restaurantId, p_device_id: deviceId, p_token_hash: tokenHash, p_expires_at: null,
  });
  if (error) return reply(400, { error: "credential_issue_failed" });
  return reply(200, { device_id: deviceId, token, token_version: version, warning: "Store this token securely. It is shown only once; rotating it invalidates the previous token." });
});
