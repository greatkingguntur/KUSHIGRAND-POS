import { createClient } from "https://esm.sh/@supabase/supabase-js@2";

/// Accepts either an owner/manager Supabase JWT plus x-pos-device-token,
/// or a standalone 256-bit device bearer token. Device-only requests have no
/// user actor; audit rows are attributed to the authenticated device instead.
export async function authenticateSyncDevice(
  request: Request,
  admin: ReturnType<typeof createClient>,
  supabaseUrl: string,
  anonKey: string,
  restaurantId: string,
  deviceId: string,
): Promise<{ actorUserId: string | null; error?: string; status?: number }> {
  const authorization = request.headers.get("Authorization");
  if (!authorization?.startsWith("Bearer ")) {
    return { actorUserId: null, error: "device_credential_required", status: 401 };
  }
  const bearer = authorization.slice(7).trim();
  let actorUserId: string | null = null;
  let deviceToken = request.headers.get("x-pos-device-token")?.trim() ?? "";

  // A raw device token is exactly 32 random bytes encoded as 64 hex chars.
  if (/^[0-9a-fA-F]{64}$/.test(bearer)) {
    deviceToken = bearer;
  } else {
    const userClient = createClient(supabaseUrl, anonKey, {
      global: { headers: { Authorization: authorization } },
      auth: { persistSession: false, autoRefreshToken: false },
    });
    const { data, error } = await userClient.auth.getUser();
    if (error || !data.user) {
      return { actorUserId: null, error: "invalid_session", status: 401 };
    }
    actorUserId = data.user.id;
    const { data: membership, error: membershipError } = await admin
      .from("restaurant_memberships")
      .select("id")
      .eq("restaurant_id", restaurantId)
      .eq("user_id", actorUserId)
      .eq("status", "active")
      .maybeSingle();
    if (membershipError || !membership) {
      return { actorUserId: null, error: "active_membership_required", status: 403 };
    }
  }

  if (!/^[0-9a-fA-F]{64}$/.test(deviceToken)) {
    return { actorUserId: null, error: "device_credential_required", status: 401 };
  }
  const tokenHash = Array.from(
    new Uint8Array(await crypto.subtle.digest("SHA-256", new TextEncoder().encode(deviceToken))),
    (byte) => byte.toString(16).padStart(2, "0"),
  ).join("");
  const { data, error } = await admin.rpc("verify_pos_device_credential", {
    p_restaurant_id: restaurantId,
    p_device_id: deviceId,
    p_token_hash: tokenHash,
  });
  if (error || data !== true) {
    return { actorUserId: null, error: "invalid_device_credential", status: 401 };
  }
  return { actorUserId };
}
