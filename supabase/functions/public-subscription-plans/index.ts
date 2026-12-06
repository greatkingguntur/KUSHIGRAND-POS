import { createClient } from "https://esm.sh/@supabase/supabase-js@2";

const allowedOrigin = "https://funtastikpos.co.in";
const headers = {
  "Access-Control-Allow-Origin": allowedOrigin,
  "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type, x-supabase-api-version",
  "Access-Control-Allow-Methods": "GET, OPTIONS",
  "Cache-Control": "public, max-age=60, s-maxage=60",
  "Vary": "Origin",
};
const respond = (status: number, body: Record<string, unknown>) =>
  new Response(JSON.stringify(body), { status, headers: { ...headers, "Content-Type": "application/json" } });

Deno.serve(async (request: Request) => {
  if (request.method === "OPTIONS") return new Response("ok", { headers });
  if (request.method !== "GET") return respond(405, { error: "method_not_allowed" });

  const url = Deno.env.get("SUPABASE_URL");
  const serviceRoleKey = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY");
  if (!url || !serviceRoleKey) return respond(503, { error: "service_unavailable" });

  const admin = createClient(url, serviceRoleKey, {
    auth: { persistSession: false, autoRefreshToken: false },
  });
  const { data, error } = await admin.from("subscription_plans")
    .select("id,code,name,description,monthly_price_paise,annual_price_paise,trial_days,trial_price_paise,max_devices,max_staff,features")
    .eq("is_active", true)
    .order("monthly_price_paise", { ascending: true });

  if (error) {
    console.error("Public subscription plan lookup failed", error);
    return respond(500, { error: "plans_unavailable" });
  }
  return respond(200, { plans: data ?? [] });
});
