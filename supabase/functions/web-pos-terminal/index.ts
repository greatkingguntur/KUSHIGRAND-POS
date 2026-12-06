import { createClient } from "https://esm.sh/@supabase/supabase-js@2";

const cors = {
  "Access-Control-Allow-Origin": "https://funtastikpos.co.in",
  "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
};
const json = (status: number, body: Record<string, unknown>) =>
  new Response(JSON.stringify(body), { status, headers: { ...cors, "Content-Type": "application/json" } });

Deno.serve(async (request: Request) => {
  if (request.method === "OPTIONS") return new Response("ok", { headers: cors });
  if (request.method !== "POST") return json(405, { error: "method_not_allowed" });

  const url = Deno.env.get("SUPABASE_URL");
  const anon = Deno.env.get("SUPABASE_ANON_KEY");
  const service = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY");
  if (!url || !anon || !service) return json(503, { error: "server_not_configured" });

  const authorization = request.headers.get("Authorization");
  if (!authorization?.startsWith("Bearer ")) return json(401, { error: "authentication_required" });
  const userClient = createClient(url, anon, {
    global: { headers: { Authorization: authorization } },
    auth: { persistSession: false, autoRefreshToken: false },
  });
  const { data: authData, error: authError } = await userClient.auth.getUser();
  const user = authData.user;
  if (authError || !user || !user.email_confirmed_at) return json(401, { error: "verified_session_required" });

  let body: Record<string, unknown>;
  try {
    const raw = await request.text();
    if (raw.length > 8192) return json(413, { error: "request_too_large" });
    const parsed = JSON.parse(raw);
    if (!parsed || typeof parsed !== "object" || Array.isArray(parsed)) return json(400, { error: "invalid_request" });
    body = parsed as Record<string, unknown>;
  } catch {
    return json(400, { error: "invalid_json" });
  }
  const restaurantId = body.restaurant_id;
  const appRole = body.app_role;
  const displayName = typeof body.display_name === "string" ? body.display_name.trim() : "Funtastik Web";
  if (typeof restaurantId !== "string" || !["master", "billing", "waiter", "kitchen"].includes(String(appRole)) ||
      displayName.length < 1 || displayName.length > 80) return json(400, { error: "invalid_terminal_request" });

  const admin = createClient(url, service, { auth: { persistSession: false, autoRefreshToken: false } });
  const { data: membership, error: memberError } = await admin.from("restaurant_memberships")
    .select("role,status,restaurants!inner(status)")
    .eq("restaurant_id", restaurantId).eq("user_id", user.id).eq("status", "active")
    .eq("restaurants.status", "active").maybeSingle();
  if (memberError || !membership) return json(403, { error: "active_restaurant_membership_required" });

  const allowedRole: Record<string, string[]> = {
    owner: ["master", "billing", "waiter", "kitchen"],
    manager: ["master", "billing", "waiter", "kitchen"],
    cashier: ["billing"],
    server: ["waiter"],
    kitchen: ["kitchen"],
  };
  if (!allowedRole[membership.role]?.includes(String(appRole))) return json(403, { error: "role_not_permitted_for_terminal" });

  const { data: entitled, error: entitlementError } = await admin.rpc("restaurant_has_app_entitlement", {
    p_restaurant_id: restaurantId, p_app_role: appRole,
  });
  if (entitlementError || entitled !== true) return json(403, { error: "app_entitlement_required" });

  if (appRole === "waiter" || appRole === "kitchen") {
    const { data: master } = await admin.from("pos_devices").select("id")
      .eq("restaurant_id", restaurantId).eq("app_role", "master").eq("status", "active").limit(1).maybeSingle();
    if (!master) return json(409, { error: "master_terminal_required_first" });
  }

  const { data: planRows, error: planError } = await admin.from("restaurant_subscriptions")
    .select("subscription_plans!inner(max_devices)")
    .eq("restaurant_id", restaurantId).in("status", ["active", "trialing"]).limit(1);
  if (planError || !planRows?.length) return json(403, { error: "active_subscription_required" });
  const plan = Array.isArray(planRows[0].subscription_plans) ? planRows[0].subscription_plans[0] : planRows[0].subscription_plans;
  const maxDevices = Number(plan?.max_devices);
  if (!Number.isInteger(maxDevices) || maxDevices < 1) return json(503, { error: "device_limit_not_configured" });

  const { count, error: countError } = await admin.from("pos_devices").select("id", { count: "exact", head: true })
    .eq("restaurant_id", restaurantId).eq("status", "active");
  if (countError) return json(500, { error: "device_count_failed" });
  // Reuse an existing active browser terminal for this user and app role.
  const { data: existing } = await admin.from("pos_devices").select("id")
    .eq("restaurant_id", restaurantId).eq("registered_by", user.id).eq("app_role", appRole)
    .eq("platform", "web").eq("status", "active").limit(1).maybeSingle();

  let deviceId = existing?.id as string | undefined;
  if (!deviceId) {
    if ((count ?? 0) >= maxDevices) return json(409, { error: "device_limit_reached", max_devices: maxDevices });
    const { data: created, error: createError } = await admin.from("pos_devices").insert({
      restaurant_id: restaurantId, display_name: displayName, app_role: appRole,
      platform: "web", status: "active", registered_by: user.id,
    }).select("id").single();
    if (createError || !created) return json(500, { error: "terminal_registration_failed" });
    deviceId = created.id;
    await admin.from("audit_events").insert({
      restaurant_id: restaurantId, actor_user_id: user.id, device_id: deviceId,
      action: "web_pos_terminal_registered", entity_type: "pos_device", entity_id: deviceId,
      details: { app_role: appRole, platform: "web" },
    });
  }

  const tokenBytes = crypto.getRandomValues(new Uint8Array(32));
  const token = Array.from(tokenBytes, (b) => b.toString(16).padStart(2, "0")).join("");
  const digest = await crypto.subtle.digest("SHA-256", new TextEncoder().encode(token));
  const tokenHash = Array.from(new Uint8Array(digest), (b) => b.toString(16).padStart(2, "0")).join("");
  const expiresAt = new Date(Date.now() + 12 * 60 * 60 * 1000).toISOString();
  const { error: credentialError } = await admin.rpc("set_pos_device_credential", {
    p_restaurant_id: restaurantId, p_device_id: deviceId, p_token_hash: tokenHash, p_expires_at: expiresAt,
  });
  if (credentialError) return json(500, { error: "terminal_credential_issue_failed" });

  return json(200, { device_id: deviceId, device_token: token, app_role: appRole, expires_at: expiresAt });
});
