import { createClient } from "https://esm.sh/@supabase/supabase-js@2";
import { readBoundedJson } from "../sync-batch/request_body.ts";

const cors = { "Access-Control-Allow-Origin": "*", "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type", "Access-Control-Allow-Methods": "POST, OPTIONS" };
const json = (status: number, body: Record<string, unknown>) => new Response(JSON.stringify(body), { status, headers: { ...cors, "Content-Type": "application/json" } });

async function authorize(request: Request) {
  const authorization = request.headers.get("Authorization");
  if (!authorization?.startsWith("Bearer ")) return { error: json(401, { error: "authentication_required" }) };
  const url = Deno.env.get("SUPABASE_URL"), anon = Deno.env.get("SUPABASE_ANON_KEY"), service = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY");
  if (!url || !anon || !service) return { error: json(500, { error: "server_configuration_error" }) };
  const user = createClient(url, anon, { global: { headers: { Authorization: authorization } }, auth: { persistSession: false, autoRefreshToken: false } });
  const { data, error } = await user.auth.getUser();
  if (error || !data.user) return { error: json(401, { error: "invalid_session" }) };
  const admin = createClient(url, service, { auth: { persistSession: false, autoRefreshToken: false } });
  const { data: platformAdmin } = await admin.from("platform_admins").select("user_id")
    .eq("user_id", data.user.id).eq("status", "active").maybeSingle();
  if (!platformAdmin) return { error: json(403, { error: "platform_admin_required" }) };
  return { admin, actorId: data.user.id };
}

Deno.serve(async (request: Request) => {
  if (request.method === "OPTIONS") return new Response("ok", { headers: cors });
  if (request.method !== "POST") return json(405, { error: "method_not_allowed" });
  const auth = await authorize(request);
  if ("error" in auth) return auth.error;
  const parsed = await readBoundedJson(request, 64 * 1024);
  if (!parsed.ok) {
    return json(parsed.error === "request_too_large" ? 413 : 400, { error: parsed.error });
  }
  if (!parsed.value || typeof parsed.value !== "object" || Array.isArray(parsed.value)) {
    return json(400, { error: "invalid_request" });
  }
  const body = parsed.value as Record<string, unknown>;
  const action = body.action;
  if (action === "list") {
    const { data, error } = await auth.admin.from("subscription_plans")
      .select("*").order("monthly_price_paise",{ascending:true});
    if (error) return json(500,{error:"plan_list_failed"});
    return json(200,{plans:data ?? []});
  }
  if (action !== "save") return json(400,{error:"invalid_action"});
  const p = body.plan as Record<string, unknown> | undefined;
  const features = p?.features;
  const enabledApps = features && typeof features === "object" && !Array.isArray(features)
    ? (features as Record<string, unknown>).enabled_apps
    : undefined;
  const allowedApps = new Set(["master", "billing", "waiter", "kitchen"]);
  if (!p || typeof p.code!=="string" || typeof p.name!=="string" ||
      !Number.isInteger(p.monthly_price_paise) || !Number.isInteger(p.annual_price_paise) ||
      !Number.isInteger(p.trial_days) || !Number.isInteger(p.trial_price_paise) || !Number.isInteger(p.max_devices) ||
      !Number.isInteger(p.max_staff) || !features || typeof features!=="object" ||
      Array.isArray(features) || !Array.isArray(enabledApps) || enabledApps.length===0 ||
      enabledApps.some((app) => typeof app!=="string" || !allowedApps.has(app)) ||
      new Set(enabledApps).size!==enabledApps.length)
    return json(400,{error:"invalid_plan_or_app_entitlements"});
  const { data, error } = await auth.admin.rpc("save_subscription_plan",{
    p_actor_user_id:auth.actorId,p_plan_id:typeof p.id==="string"?p.id:null,
    p_code:p.code,p_name:p.name,p_description:typeof p.description==="string"?p.description:"",
    p_monthly_price_paise:p.monthly_price_paise,p_annual_price_paise:p.annual_price_paise,
    p_trial_days:p.trial_days,p_trial_price_paise:p.trial_price_paise,p_max_devices:p.max_devices,p_max_staff:p.max_staff,
    p_features:p.features ?? {},p_is_active:p.is_active!==false,
  });
  if (error) return json(error.code==="P0002"?404:400,{error:"plan_save_failed"});
  return json(200,{plan_id:data});
});
