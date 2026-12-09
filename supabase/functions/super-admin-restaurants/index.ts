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
  const page = body.page ?? 1, pageSize = body.page_size ?? 25;
  if (typeof page !== "number" || !Number.isInteger(page) || page < 1 ||
      typeof pageSize !== "number" || !Number.isInteger(pageSize) || pageSize < 1 || pageSize > 100)
    return json(400, { error: "invalid_pagination" });
  const from = (page - 1) * pageSize, to = from + pageSize - 1;
  const search = typeof body.search === "string" ? body.search.trim().slice(0,100) : "";
  const status = typeof body.status === "string" ? body.status : "";
  let query = auth.admin.from("restaurants").select("id,name,status,timezone,currency_code,created_at,updated_at,restaurant_memberships(role,status,user_id),restaurant_subscriptions(id,status,trial_ends_at,current_period_ends_at,plan_id)", { count: "exact" });
  if (search) query = query.ilike("name", `%${search.replace(/[%_]/g, "\\$&")}%`);
  if (["pending","active","suspended","closed"].includes(status)) query = query.eq("status",status);
  const { data, error, count } = await query.order("created_at",{ascending:false}).range(from,to);
  if (error) return json(500,{error:"restaurant_list_failed"});
  return json(200,{restaurants:data ?? [],page,page_size:pageSize,total:count ?? 0});
});
