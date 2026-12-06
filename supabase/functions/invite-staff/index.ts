import { createClient } from "https://esm.sh/@supabase/supabase-js@2";
import { readBoundedJson } from "../sync-batch/request_body.ts";

const cors = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
};
const json = (status: number, body: Record<string, unknown>) =>
  new Response(JSON.stringify(body), { status, headers: { ...cors, "Content-Type": "application/json" } });

const roles = new Set(["manager", "cashier", "server", "kitchen"]);
const emailPattern = /^[^\s@]+@[^\s@]+\.[^\s@]+$/;

Deno.serve(async (request: Request) => {
  if (request.method === "OPTIONS") return new Response("ok", { headers: cors });
  if (request.method !== "POST") return json(405, { error: "method_not_allowed" });

  const authorization = request.headers.get("Authorization");
  if (!authorization?.startsWith("Bearer ")) return json(401, { error: "authentication_required" });
  const url = Deno.env.get("SUPABASE_URL");
  const anon = Deno.env.get("SUPABASE_ANON_KEY");
  const service = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY");
  if (!url || !anon || !service) return json(500, { error: "server_configuration_error" });

  const caller = createClient(url, anon, {
    global: { headers: { Authorization: authorization } },
    auth: { persistSession: false, autoRefreshToken: false },
  });
  const { data: auth, error: authError } = await caller.auth.getUser();
  if (authError || !auth.user?.email_confirmed_at) return json(401, { error: "verified_account_required" });

  const parsed = await readBoundedJson(request, 16 * 1024);
  if (!parsed.ok) return json(parsed.error === "request_too_large" ? 413 : 400, { error: parsed.error });
  if (!parsed.value || typeof parsed.value !== "object" || Array.isArray(parsed.value)) return json(400, { error: "invalid_request" });

  const body = parsed.value as Record<string, unknown>;
  const restaurantId = body.restaurant_id;
  const email = typeof body.email === "string" ? body.email.trim().toLowerCase() : "";
  const role = body.role;
  const permissions = body.permissions ?? {};
  if (typeof restaurantId !== "string" || !emailPattern.test(email) || email.length > 254 ||
      typeof role !== "string" || !roles.has(role) ||
      !permissions || typeof permissions !== "object" || Array.isArray(permissions)) {
    return json(400, { error: "invalid_invitation_details" });
  }

  const admin = createClient(url, service, { auth: { persistSession: false, autoRefreshToken: false } });
  const { data: membership } = await admin.from("restaurant_memberships")
    .select("role").eq("restaurant_id", restaurantId).eq("user_id", auth.user.id)
    .eq("status", "active").maybeSingle();
  if (!membership || !["owner", "manager"].includes(membership.role)) {
    return json(403, { error: "owner_or_manager_required" });
  }
  const { data: restaurant } = await admin.from("restaurants").select("id,status")
    .eq("id", restaurantId).eq("status", "active").maybeSingle();
  if (!restaurant) return json(404, { error: "restaurant_not_found_or_inactive" });

  const { data: invitation, error: insertError } = await admin
    .from("restaurant_staff_invitations")
    .insert({
      restaurant_id: restaurantId,
      email,
      role,
      permissions,
      invited_by: auth.user.id,
      status: "pending",
      expires_at: new Date(Date.now() + 7 * 24 * 60 * 60 * 1000).toISOString(),
    })
    .select("id")
    .single();
  if (insertError || !invitation) return json(409, { error: "invitation_already_pending_or_invalid" });

  const redirectTo = new URL("accept-invitation.html", Deno.env.get("FUNTASTIK_SITE_URL") ?? "https://funtastikpos.co.in/");
  redirectTo.searchParams.set("invitation_id", invitation.id);
  const { error: inviteError } = await admin.auth.admin.inviteUserByEmail(email, {
    redirectTo: redirectTo.toString(),
    data: { funtastik_invitation_id: invitation.id },
  });
  if (inviteError) {
    await admin.from("restaurant_staff_invitations").delete().eq("id", invitation.id);
    const alreadyRegistered = /already.*registered|already.*exists/i.test(inviteError.message);
    return json(alreadyRegistered ? 409 : 502, {
      error: alreadyRegistered ? "email_already_registered_use_existing_account_invitation_flow" : "invitation_email_failed",
    });
  }

  await admin.from("audit_events").insert({
    restaurant_id: restaurantId,
    actor_user_id: auth.user.id,
    action: "staff_invitation_sent",
    entity_type: "restaurant_staff_invitation",
    entity_id: invitation.id,
    details: { email, role, expires_in_days: 7 },
  });
  return json(200, { invitation_id: invitation.id, status: "sent", expires_in_days: 7 });
});
