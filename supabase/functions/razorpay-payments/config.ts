export type RazorpayMode = "test" | "live";

/**
 * Fail closed unless the deployment explicitly selects a mode and the API
 * key belongs to that mode. Never silently send live traffic with test keys
 * or test traffic with live keys.
 */
export function resolveRazorpayMode(mode: string | undefined, keyId: string | undefined): RazorpayMode | null {
  if (!keyId || (mode !== "test" && mode !== "live")) return null;
  if (mode === "test" && keyId.startsWith("rzp_test_")) return "test";
  if (mode === "live" && keyId.startsWith("rzp_live_")) return "live";
  return null;
}
