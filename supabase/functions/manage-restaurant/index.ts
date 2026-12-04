import { createClient } from "https://esm.sh/@supabase/supabase-js@2";

const cors = { "Access-Control-Allow-Origin": "*", "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type", "Access-Control-Allow-Methods": "POST, OPTIONS" };
const json = (status: number, body: Record<string, unknown>) => new Response(JSON.stringify(body), { status, headers: { ...cors, "Content-Type": "application/json" } });

Deno.serve(async (request: Request) => {
  if (request.method === "OPTIONS") return new Response("ok", { headers: cors });
  if (request.method !== "POST") return json(405, { error: "method_not_allowed" });
  const authorization = request.headers.get("Authorization");
  if (!authorization?.startsWith("Bearer ")) return json(401, { error: "authentication_required" });
  const url = Deno.env.get("SUPABASE_URL"), anon = Deno.env.get("SUPABASE_ANON_KEY"), service = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY");
  if (!url || !anon || !service) return json(500, { error: "server_configuration_error" });
  const user = createClient(url, anon, { global: { headers: { Authorization: authorization } }, auth: { persistSession: false, autoRefreshToken: false } });
  const { data: authData, error: authError } = await user.auth.getUser();
  if (authError || !authData.user) return json(401, { error: "invalid_session" });
  const admin = createClient(url, service, { auth: { persistSession: false, autoRefreshToken: false } });
  const { data: platformAdmin } = await admin.from("platform_admins").select("user_id")
    .eq("user_id", authData.user.id).eq("status", "active").maybeSingle();
  if (!platformAdmin) return json(403, { error: "platform_admin_required" });

  let body: Record<string, unknown>;
  try { body = await request.json(); } catch { return json(400, { error: "invalid_json" }); }
  const restaurantId = body.restaurant_id, action = body.action, reason = body.reason;
  if (typeof restaurantId !== "string" || !["suspend", "reactivate"].includes(String(action)) ||
      (reason !== undefined && (typeof reason !== "string" || reason.length > 500))) return json(400, { error: "invalid_request" });

  const nextStatus = action === "suspend" ? "suspended" : "active";
  const { data: restaurant, error } = await admin.from("restaurants").update({ status: nextStatus, updated_at: new Date().toISOString() })
    .eq("id", restaurantId).select("id,name,status").maybeSingle();
  if (error) return json(400, { error: "restaurant_update_failed" });
  if (!restaurant) return json(404, { error: "restaurant_not_found" });

  const { error: auditError } = await admin.from("platform_audit_events").insert({
    actor_user_id: authData.user.id,
    action: action === "suspend" ? "restaurant_suspended" : "restaurant_reactivated",
    target_type: "restaurant",
    target_id: restaurantId,
    details: { reason: typeof reason === "string" ? reason : null },
  });
  if (auditError) return json(500, { error: "audit_write_failed_after_update", restaurant });
  return json(200, { restaurant });
});
