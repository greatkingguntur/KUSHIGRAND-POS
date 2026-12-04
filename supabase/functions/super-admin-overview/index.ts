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
  const { data: platformAdmin } = await admin.from("platform_admins").select("user_id,status,display_name")
    .eq("user_id", authData.user.id).eq("status", "active").maybeSingle();
  if (!platformAdmin) return json(403, { error: "platform_admin_required" });

  const [restaurants, activeRestaurants, suspendedRestaurants, subscriptions, trialing, activeSubscriptions, devices, pendingDevices] = await Promise.all([
    admin.from("restaurants").select("id", { count: "exact", head: true }),
    admin.from("restaurants").select("id", { count: "exact", head: true }).eq("status", "active"),
    admin.from("restaurants").select("id", { count: "exact", head: true }).eq("status", "suspended"),
    admin.from("restaurant_subscriptions").select("id", { count: "exact", head: true }),
    admin.from("restaurant_subscriptions").select("id", { count: "exact", head: true }).eq("status", "trialing"),
    admin.from("restaurant_subscriptions").select("id", { count: "exact", head: true }).eq("status", "active"),
    admin.from("pos_devices").select("id", { count: "exact", head: true }),
    admin.from("pos_devices").select("id", { count: "exact", head: true }).eq("status", "pending"),
  ]);
  const errors = [restaurants,activeRestaurants,suspendedRestaurants,subscriptions,trialing,activeSubscriptions,devices,pendingDevices].filter(x => x.error);
  if (errors.length) return json(500, { error: "dashboard_query_failed" });
  return json(200, {
    admin: { user_id: platformAdmin.user_id, display_name: platformAdmin.display_name },
    metrics: {
      restaurants_total: restaurants.count ?? 0,
      restaurants_active: activeRestaurants.count ?? 0,
      restaurants_suspended: suspendedRestaurants.count ?? 0,
      subscriptions_total: subscriptions.count ?? 0,
      subscriptions_trialing: trialing.count ?? 0,
      subscriptions_active: activeSubscriptions.count ?? 0,
      devices_total: devices.count ?? 0,
      devices_pending: pendingDevices.count ?? 0,
    },
  });
});
