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
  if (body.action === "start_paid_trial") {
    if (typeof body.restaurant_id !== "string" ||
        typeof body.plan_id !== "string" ||
        typeof body.payment_reference !== "string" ||
        !Number.isInteger(body.amount_paise)) {
      return json(400, { error: "paid_trial_payment_details_required" });
    }
    const { data, error } = await auth.admin.rpc("start_paid_restaurant_trial", {
      p_actor_user_id: auth.actorId,
      p_restaurant_id: body.restaurant_id,
      p_plan_id: body.plan_id,
      p_payment_reference: body.payment_reference.trim(),
      p_amount_paise: body.amount_paise,
    });
    if (error) return json(error.code === "P0002" ? 404 : 400, {
      error: error.message || "paid_trial_activation_failed",
    });
    return json(200, { subscription_id: data });
  }
  if (body.action === "list") {
    const { data, error } = await auth.admin.from("restaurant_subscriptions")
      .select("*,restaurants(id,name,status),subscription_plans(id,code,name,monthly_price_paise,annual_price_paise,features,is_active)")
      .order("updated_at",{ascending:false}).limit(100);
    if (error) return json(500,{error:"subscription_list_failed"});
    return json(200,{subscriptions:data ?? []});
  }
  if (body.action !== "set" || typeof body.restaurant_id!=="string" ||
      typeof body.status!=="string" ||
      (body.plan_id!==null && body.plan_id!==undefined && typeof body.plan_id!=="string") ||
      (body.reason!==undefined && (typeof body.reason!=="string" || body.reason.length>500)))
    return json(400,{error:"invalid_subscription"});
  const periodStart = typeof body.period_starts_at==="string"?body.period_starts_at:null;
  const periodEnd = typeof body.period_ends_at==="string"?body.period_ends_at:null;
  const trialEnd = typeof body.trial_ends_at==="string"?body.trial_ends_at:null;
  const { data, error } = await auth.admin.rpc("set_restaurant_subscription",{
    p_actor_user_id:auth.actorId,p_restaurant_id:body.restaurant_id,
    p_plan_id:typeof body.plan_id==="string"?body.plan_id:null,p_status:body.status,
    p_period_starts_at:periodStart,p_period_ends_at:periodEnd,
    p_trial_ends_at:trialEnd,p_override_reason:typeof body.reason==="string"?body.reason:null,
  });
  if (error) return json(error.code==="P0002"?404:400,{error:"subscription_update_failed"});
  return json(200,{subscription_id:data});
});
