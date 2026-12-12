import { createClient } from "https://esm.sh/@supabase/supabase-js@2";
import { readBoundedJson } from "../sync-batch/request_body.ts";

const cors = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
};
const json = (status: number, body: Record<string, unknown>) =>
  new Response(JSON.stringify(body), { status, headers: { ...cors, "Content-Type": "application/json" } });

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
  const { data: authData, error: authError } = await caller.auth.getUser();
  if (authError || !authData.user?.email_confirmed_at) return json(401, { error: "verified_account_required" });

  const parsed = await readBoundedJson(request, 16 * 1024);
  if (!parsed.ok) return json(parsed.error === "request_too_large" ? 413 : 400, { error: parsed.error });
  if (!parsed.value || typeof parsed.value !== "object" || Array.isArray(parsed.value)) {
    return json(400, { error: "invalid_request" });
  }

  const body = parsed.value as Record<string, unknown>;
  const restaurantId = body.restaurant_id;
  const targetUserId = body.user_id;
  const confirmation = body.confirmation;
  if (typeof restaurantId !== "string" || typeof targetUserId !== "string" ||
      confirmation !== "DELETE_LOGIN_PERMANENTLY" || targetUserId === authData.user.id) {
    return json(400, { error: "invalid_permanent_deletion_request" });
  }

  const admin = createClient(url, service, { auth: { persistSession: false, autoRefreshToken: false } });

  // Only an active owner of this restaurant can initiate the operation.
  const { data: actorMembership, error: actorError } = await admin.from("restaurant_memberships")
    .select("role").eq("restaurant_id", restaurantId).eq("user_id", authData.user.id)
    .eq("status", "active").maybeSingle();
  if (actorError) return json(500, { error: "owner_membership_lookup_failed" });
  if (String(actorMembership?.role ?? "").toLowerCase() !== "owner") {
    return json(403, { error: "restaurant_owner_required" });
  }

  const { data: targetMemberships, error: targetMembershipError } = await admin.from("restaurant_memberships")
    .select("restaurant_id,role").eq("user_id", targetUserId);
  if (targetMembershipError) return json(500, { error: "target_membership_lookup_failed" });
  if (!targetMemberships?.length) return json(404, { error: "staff_membership_not_found" });
  if (targetMemberships.some((m) => String(m.role).toLowerCase() === "owner")) {
    return json(409, { error: "owner_accounts_cannot_be_deleted_from_staff_management" });
  }
  // Permanent Auth deletion is global. Do not silently remove access from any
  // other restaurant the person belongs to.
  if (targetMemberships.length !== 1 || targetMemberships[0].restaurant_id !== restaurantId) {
    return json(409, { error: "staff_has_other_restaurant_memberships_remove_those_first" });
  }

  const { data: ownedRestaurants, error: ownershipError } = await admin.from("restaurants")
    .select("id").eq("created_by", targetUserId).limit(1);
  if (ownershipError) return json(500, { error: "ownership_lookup_failed" });
  if (ownedRestaurants?.length) return json(409, { error: "staff_owns_a_restaurant_transfer_ownership_first" });

  const { data: blockers, error: blockerError } = await admin.rpc("inspect_auth_user_delete_blockers", {
    p_user_id: targetUserId,
  });
  if (blockerError) {
    console.error("staff Auth deletion preflight failed", blockerError);
    return json(500, { error: "auth_deletion_preflight_failed_apply_latest_migration" });
  }
  if (Array.isArray(blockers) && blockers.length) {
    return json(409, { error: "auth_user_has_restrictive_business_history", blockers });
  }

  const { data: targetAuth, error: targetAuthError } = await admin.auth.admin.getUserById(targetUserId);
  if (targetAuthError || !targetAuth.user) return json(404, { error: "auth_user_not_found" });

  // Preserve a durable audit event under the owner actor, not the deleted user.
  const { error: auditError } = await admin.from("audit_events").insert({
    restaurant_id: restaurantId,
    actor_user_id: authData.user.id,
    action: "staff_auth_account_permanently_deleted",
    entity_type: "auth_user",
    entity_id: targetUserId,
    details: { staff_email: targetAuth.user.email ?? null, role: targetMemberships[0].role },
  });
  if (auditError) return json(500, { error: "deletion_audit_write_failed" });

  // Revoke accepted invitations and remove the single restaurant membership.
  const { error: invitationError } = await admin.from("restaurant_staff_invitations")
    .update({ status: "revoked", accepted_by: null, accepted_at: null, updated_at: new Date().toISOString() })
    .eq("restaurant_id", restaurantId).eq("accepted_by", targetUserId).eq("status", "accepted");
  if (invitationError) return json(500, { error: "staff_invitation_revocation_failed" });

  const { error: membershipDeleteError } = await admin.from("restaurant_memberships")
    .delete().eq("restaurant_id", restaurantId).eq("user_id", targetUserId);
  if (membershipDeleteError) return json(500, { error: "staff_membership_removal_failed" });

  const { error: deleteError } = await admin.auth.admin.deleteUser(targetUserId);
  if (deleteError) {
    console.error("staff Auth account deletion failed after membership removal", deleteError);
    return json(502, {
      error: "auth_delete_failed_membership_removed",
      message: "Restaurant access was removed, but the Auth login could not be deleted. Contact support before retrying.",
    });
  }

  return json(200, { deleted: true, auth_account_deleted: true, membership_removed: true, business_history_preserved: true });
});
