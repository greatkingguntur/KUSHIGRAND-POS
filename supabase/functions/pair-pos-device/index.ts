import { createClient } from "https://esm.sh/@supabase/supabase-js@2";
import { readBoundedJson } from "../sync-batch/request_body.ts";

const cors = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
};
const reply = (status: number, body: Record<string, unknown>) =>
  new Response(JSON.stringify(body), {
    status,
    headers: { ...cors, "Content-Type": "application/json", "Cache-Control": "no-store" },
  });

const hex = (bytes: Uint8Array) =>
  Array.from(bytes, (b) => b.toString(16).padStart(2, "0")).join("");
const digest = async (value: string) =>
  hex(new Uint8Array(await crypto.subtle.digest("SHA-256", new TextEncoder().encode(value))));
const randomHex = (size = 32) => {
  const bytes = new Uint8Array(size);
  crypto.getRandomValues(bytes);
  return hex(bytes);
};
const pairingAlphabet = "23456789ABCDEFGHJKLMNPQRSTUVWXYZ";
const newPairingCode = () => {
  const bytes = new Uint8Array(10);
  crypto.getRandomValues(bytes);
  return Array.from(bytes, (byte) => pairingAlphabet[byte % pairingAlphabet.length]).join("");
};
const isUuid = (value: unknown): value is string =>
  typeof value === "string" &&
  /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i.test(value);

Deno.serve(async (request: Request) => {
  if (request.method === "OPTIONS") return new Response("ok", { headers: cors });
  if (request.method !== "POST") return reply(405, { error: "method_not_allowed" });

  const url = Deno.env.get("SUPABASE_URL");
  const anon = Deno.env.get("SUPABASE_ANON_KEY");
  const service = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY");
  if (!url || !anon || !service) return reply(500, { error: "server_configuration_error" });

  const parsed = await readBoundedJson(request, 64 * 1024);
  if (!parsed.ok) {
    return reply(parsed.error === "request_too_large" ? 413 : 400, { error: parsed.error });
  }
  if (!parsed.value || typeof parsed.value !== "object" || Array.isArray(parsed.value)) {
    return reply(400, { error: "invalid_request" });
  }
  const body = parsed.value as Record<string, unknown>;

  const admin = createClient(url, service, {
    auth: { persistSession: false, autoRefreshToken: false },
  });
  const action = body.action;

  if (action === "create") {
    const authorization = request.headers.get("Authorization");
    if (!authorization?.startsWith("Bearer ")) return reply(401, { error: "authentication_required" });
    const user = createClient(url, anon, {
      global: { headers: { Authorization: authorization } },
      auth: { persistSession: false, autoRefreshToken: false },
    });
    const { data: authData, error: authError } = await user.auth.getUser();
    if (authError || !authData.user) return reply(401, { error: "invalid_session" });

    const restaurantId = body.restaurant_id;
    const appRole = body.app_role;
    const platform = body.platform ?? "android";
    const displayName = typeof body.display_name === "string" ? body.display_name.trim() : "";
    if (!isUuid(restaurantId) ||
        !["billing", "waiter", "kitchen"].includes(String(appRole)) ||
        !["android", "ios", "web", "other"].includes(String(platform)) ||
        displayName.length < 1 || displayName.length > 80) {
      return reply(400, { error: "invalid_pairing_request" });
    }

    const { data: membership, error: membershipError } = await admin
      .from("restaurant_memberships")
      .select("role")
      .eq("restaurant_id", restaurantId)
      .eq("user_id", authData.user.id)
      .eq("status", "active")
      .maybeSingle();
    if (membershipError || !membership || !["owner", "manager"].includes(membership.role)) {
      return reply(403, { error: "owner_or_manager_required" });
    }

    const { data: master, error: masterError } = await admin
      .from("pos_devices")
      .select("id")
      .eq("restaurant_id", restaurantId)
      .eq("app_role", "master")
      .eq("status", "active")
      .limit(1)
      .maybeSingle();
    if (masterError || !master) return reply(409, { error: "active_master_pos_required" });

    const code = newPairingCode();
    const codeHash = await digest(code);
    const expiresAt = new Date(Date.now() + 5 * 60 * 1000).toISOString();
    const { data: pairingId, error } = await admin.rpc("create_pos_device_pairing", {
      p_restaurant_id: restaurantId,
      p_code_hash: codeHash,
      p_app_role: appRole,
      p_platform: platform,
      p_display_name: displayName,
      p_created_by: authData.user.id,
      p_expires_at: expiresAt,
    });
    if (error || typeof pairingId !== "string") {
      return reply(400, { error: "pairing_creation_failed" });
    }
    return reply(200, {
      pairing_id: pairingId,
      code,
      app_role: appRole,
      display_name: displayName,
      expires_at: expiresAt,
      expires_in_seconds: 300,
      warning: "This code is single-use. Share it only with the intended terminal.",
    });
  }

  if (action === "abandon") {
    const deviceId = body.device_id;
    const token = typeof body.token === "string" ? body.token : "";
    if (!isUuid(deviceId) || !/^[0-9a-f]{64}$/i.test(token)) {
      return reply(400, { error: "invalid_abandon_request" });
    }
    const { data: device, error: deviceError } = await admin
      .from("pos_devices")
      .select("restaurant_id")
      .eq("id", deviceId)
      .maybeSingle();
    if (deviceError || !device) return reply(404, { error: "device_not_found" });
    const { data: credential, error: credentialError } = await admin
      .from("pos_device_credentials")
      .select("id")
      .eq("restaurant_id", device.restaurant_id)
      .eq("device_id", deviceId)
      .eq("token_hash", await digest(token))
      .maybeSingle();
    if (credentialError || !credential) return reply(403, { error: "credential_proof_invalid" });
    const { data: revoked, error: revokeError } = await admin.rpc("revoke_pos_device_credential", {
      p_restaurant_id: device.restaurant_id,
      p_device_id: deviceId,
    });
    if (revokeError || revoked !== true) return reply(409, { error: "credential_revoke_failed" });
    return reply(200, { revoked: true });
  }

  if (action === "claim") {
    const code = typeof body.code === "string" ? body.code.trim().toUpperCase() : "";
    const expectedRole = body.expected_app_role;
    if (!/^[23456789ABCDEFGHJKLMNPQRSTUVWXYZ]{10}$/.test(code) ||
        !["billing", "waiter", "kitchen"].includes(String(expectedRole))) {
      return reply(400, { error: "invalid_pairing_code_or_role" });
    }
    const codeHash = await digest(code);
    const token = randomHex(32);
    const { data, error } = await admin.rpc("claim_pos_device_pairing", {
      p_code_hash: codeHash,
      p_token_hash: await digest(token),
      p_expected_app_role: expectedRole,
    });
    if (error || !data || typeof data !== "object") {
      return reply(400, { error: "pairing_claim_failed", message: "The code may be invalid, expired, already used, or no longer eligible." });
    }
    const result = data as Record<string, unknown>;
    if (result.error === "wrong_terminal") {
      return reply(409, { error: "pairing_code_invalid_expired_or_wrong_terminal" });
    }
    if (!isUuid(result.restaurant_id) || !isUuid(result.device_id) ||
        typeof result.token_version !== "number" || typeof result.app_role !== "string") {
      return reply(500, { error: "pairing_response_invalid" });
    }
    return reply(200, {
      restaurant_id: result.restaurant_id,
      device_id: result.device_id,
      token,
      token_version: result.token_version,
      app_role: result.app_role,
      warning: "Store this token in encrypted device storage. It is returned only once.",
    });
  }

  return reply(400, { error: "unsupported_action" });
});
