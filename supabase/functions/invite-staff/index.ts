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
  if (typeof restaurantId !== "string") return json(400, { error: "invalid_restaurant_id" });

  const admin = createClient(url, service, { auth: { persistSession: false, autoRefreshToken: false } });
  const { data: membership, error: membershipError } = await admin.from("restaurant_memberships")
    .select("role").eq("restaurant_id", restaurantId).eq("user_id", auth.user.id)
    .eq("status", "active").maybeSingle();
  if (membershipError) {
    console.error("invite-staff membership lookup failed", membershipError);
    return json(500, { error: "restaurant_membership_lookup_failed" });
  }
  if (!membership || !["owner", "manager"].includes(String(membership.role).toLowerCase())) {
    return json(403, { error: "restaurant_owner_or_manager_required" });
  }

  // Look up the restaurant independently of its status so a suspended/closed
  // tenant is distinguishable from a missing ID or a database lookup failure.
  const { data: restaurant, error: restaurantError } = await admin.from("restaurants")
    .select("id,status").eq("id", restaurantId).maybeSingle();
  if (restaurantError) {
    // Return only PostgREST's structured diagnostic fields (never request
    // headers, credentials, or environment values) so production failures
    // can be diagnosed without exposing secrets.
    console.error("invite-staff restaurant lookup failed", {
      code: restaurantError.code,
      message: restaurantError.message,
      details: restaurantError.details,
      hint: restaurantError.hint,
    });
    return json(500, {
      error: "restaurant_lookup_failed",
      database_error: {
        code: restaurantError.code ?? null,
        message: restaurantError.message ?? "Unknown database error",
        details: restaurantError.details ?? null,
        hint: restaurantError.hint ?? null,
      },
    });
  }
  if (!restaurant) return json(404, { error: "restaurant_not_found" });
  if (restaurant.status !== "active") {
    return json(409, { error: "restaurant_not_active", restaurant_status: restaurant.status });
  }
  if (body.action === "list") {
    const { data, error } = await admin.from("restaurant_staff_invitations")
      .select("id,email,role,status,expires_at,created_at").eq("restaurant_id", restaurantId)
      .order("created_at", { ascending: false }).limit(50);
    if (error) return json(500, { error: "invitation_list_failed" });
    return json(200, { invitations: data ?? [] });
  }
  if (body.action === "revoke") {
    const invitationId = body.invitation_id;
    if (typeof invitationId !== "string") return json(400, { error: "invalid_invitation_id" });
    const { data, error } = await admin.from("restaurant_staff_invitations")
      .update({ status: "revoked", updated_at: new Date().toISOString() })
      .eq("id", invitationId).eq("restaurant_id", restaurantId).eq("status", "pending")
      .select("id").maybeSingle();
    if (error) return json(500, { error: "invitation_revoke_failed" });
    if (!data) return json(409, { error: "invitation_not_pending" });
    await admin.from("audit_events").insert({
      restaurant_id: restaurantId, actor_user_id: auth.user.id,
      action: "staff_invitation_revoked", entity_type: "restaurant_staff_invitation",
      entity_id: invitationId, details: {},
    });
    return json(200, { revoked: true });
  }

    const { data, error } = await admin.from("restaurant_staff_invitations")
      .select("id,email,role,status,expires_at,created_at").eq("restaurant_id", restaurantId)
      .order("created_at", { ascending: false }).limit(50);
    if (error) return json(500, { error: "invitation_list_failed" });
    return json(200, { invitations: data ?? [] });
  }
  if (!emailPattern.test(email) || email.length > 254 || typeof role !== "string" || !roles.has(role) ||
      !permissions || typeof permissions !== "object" || Array.isArray(permissions)) {
    return json(400, { error: "invalid_invitation_details" });
  }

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
    const alreadyRegistered = /already.*registered|already.*exists/i.test(inviteError.message);
    if (alreadyRegistered) {
      // Existing Funtastik users receive a one-time magic link rather than a
      // second account. Send it with Resend; never expose the generated link
      // to the browser or return it in the API response.
      const resendKey = Deno.env.get("RESEND_API_KEY");
      if (!resendKey) {
        await admin.from("restaurant_staff_invitations").delete().eq("id", invitation.id);
        return json(503, { error: "existing_user_invitation_email_not_configured" });
      }
      const { data: linkData, error: linkError } = await admin.auth.admin.generateLink({
        type: "magiclink",
        email,
        options: { redirectTo: redirectTo.toString() },
      });
      if (linkError || !linkData.properties?.action_link) {
        await admin.from("restaurant_staff_invitations").delete().eq("id", invitation.id);
        return json(502, { error: "invitation_link_generation_failed" });
      }
      const from = Deno.env.get("FUNTASTIK_EMAIL_FROM") ?? "Funtastik POS <support@funtastikpos.co.in>";
      const emailResponse = await fetch("https://api.resend.com/emails", {
        method: "POST",
        headers: { Authorization: `Bearer ${resendKey}`, "Content-Type": "application/json" },
        body: JSON.stringify({
          from,
          to: [email],
          subject: "You’re invited to join Funtastik POS",
          html: `<div style="font-family:Arial,sans-serif;max-width:560px;margin:auto;padding:28px;color:#172033"><h1>Funtastik POS</h1><h2>You’re invited!</h2><p>You’ve been invited to join a restaurant team on Funtastik POS. Use the secure link below to sign in and activate your staff access.</p><p><a href="${linkData.properties.action_link}" style="display:inline-block;padding:14px 24px;background:#159b52;color:#fff;text-decoration:none;border-radius:8px">Accept invitation</a></p><p>If you weren’t expecting this invitation, you can ignore this email.</p></div>`,
        }),
      });
      if (!emailResponse.ok) {
        await admin.from("restaurant_staff_invitations").delete().eq("id", invitation.id);
        return json(502, { error: "invitation_email_failed" });
      }
    } else {
      await admin.from("restaurant_staff_invitations").delete().eq("id", invitation.id);
      return json(502, { error: "invitation_email_failed" });
    }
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
