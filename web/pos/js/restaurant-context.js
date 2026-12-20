import { canAccessWorkspace, normalizeRole } from "./shared-business-rules.js";

export async function loadRestaurantMemberships(client) {
  const { data: { user }, error: authError } = await client.auth.getUser();
  if (authError) throw authError;
  if (!user) throw new Error("Sign in is required.");
  const { data, error } = await client
    .from("restaurant_memberships")
    .select("restaurant_id,role,status,restaurants!inner(id,name,status)")
    .eq("user_id", user.id)
    .eq("status", "active")
    .eq("restaurants.status", "active");
  if (error) throw error;
  return (data || []).flatMap((membership) => {
    const restaurant = Array.isArray(membership.restaurants)
      ? membership.restaurants[0] : membership.restaurants;
    if (!restaurant) return [];
    const role=normalizeRole(membership.role);
    return [{
      id: restaurant.id,
      name: restaurant.name || "Restaurant",
      role,
      allowedWorkspaces: ["master","billing","waiter","kitchen","hotel","delivery"].filter(workspace=>canAccessWorkspace(role,workspace)),
    }];
  });
}

export async function checkWorkspaceEntitlement(client, restaurantId, appRole) {
  const { data, error } = await client.rpc("restaurant_has_app_entitlement", {
    p_restaurant_id: restaurantId,
    p_app_role: appRole,
  });
  if (error) throw error;
  return data === true;
}

export async function loadRestaurantContext(client, restaurantId) {
  const memberships = await loadRestaurantMemberships(client);
  const restaurant = memberships.find((item) => item.id === restaurantId);
  if (!restaurant) throw new Error("You do not have an active membership for this restaurant.");
  const entitlements = await Promise.all(restaurant.allowedWorkspaces.map(async (role) => ({
    role, enabled: await checkWorkspaceEntitlement(client, restaurantId, role),
  })));
  return { ...restaurant, entitlements: entitlements.filter((item) => item.enabled).map((item) => item.role) };
}
