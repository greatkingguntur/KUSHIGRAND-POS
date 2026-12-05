const cors = {
  "Access-Control-Allow-Origin": "https://funtastikpos.co.in",
  "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
};
const json = (status: number, body: Record<string, unknown>) =>
  new Response(JSON.stringify(body), { status, headers: { ...cors, "Content-Type": "application/json" } });
const htmlEscapes: Record<string, string> = { "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;", "'": "&#39;" };
const escapeHtml = (value: unknown) => String(value ?? "").replace(/[&<>"']/g, (char) => htmlEscapes[char] || char);

Deno.serve(async (request: Request) => {
  if (request.method === "OPTIONS") return new Response("ok", { headers: cors });
  if (request.method !== "POST") return json(405, { error: "method_not_allowed" });
  const authorization = request.headers.get("Authorization");
  if (!authorization?.startsWith("Bearer ")) return json(401, { error: "authentication_required" });

  const supabaseUrl = Deno.env.get("SUPABASE_URL");
  const anonKey = Deno.env.get("SUPABASE_ANON_KEY");
  const resendKey = Deno.env.get("RESEND_API_KEY");
  const from = Deno.env.get("RESEND_FROM_EMAIL") || "Funtastik POS <support@funtastikpos.co.in>";
  if (!supabaseUrl || !anonKey || !resendKey) return json(500, { error: "purchase_enquiry_service_not_configured" });

  const { createClient } = await import("https://esm.sh/@supabase/supabase-js@2");
  const supabase = createClient(supabaseUrl, anonKey, {
    global: { headers: { Authorization: authorization } },
    auth: { persistSession: false, autoRefreshToken: false },
  });
  const { data: auth, error: authError } = await supabase.auth.getUser();
  if (authError || !auth.user?.email || !auth.user.email_confirmed_at) return json(401, { error: "verified_owner_account_required" });

  const raw = await request.text();
  if (raw.length > 16_384) return json(413, { error: "request_too_large" });
  let body: Record<string, unknown>;
  try {
    const parsed = JSON.parse(raw);
    if (!parsed || typeof parsed !== "object" || Array.isArray(parsed)) throw new Error("invalid");
    body = parsed as Record<string, unknown>;
  } catch {
    return json(400, { error: "invalid_request" });
  }

  const required = ["restaurant_name", "mobile_number", "city", "state", "plan_scope", "billing_preference"];
  if (required.some((key) => typeof body[key] !== "string" || !(body[key] as string).trim())) return json(400, { error: "required_fields_missing" });
  const phone = String(body.mobile_number).trim();
  if (!/^[+0-9() -]{8,20}$/.test(phone)) return json(400, { error: "invalid_mobile_number" });
  const outlets = Number(body.outlet_count), terminals = Number(body.terminal_count);
  if (!Number.isInteger(outlets) || outlets < 1 || outlets > 500 || !Number.isInteger(terminals) || terminals < 1 || terminals > 2000) return json(400, { error: "invalid_outlet_or_terminal_count" });
  const products = Array.isArray(body.products) ? body.products.filter((v) => ["Master POS", "Billing POS", "Waiter POS", "Kitchen POS"].includes(String(v))) : [];
  if (!products.length || body.callback_consent !== true) return json(400, { error: "product_selection_and_callback_consent_required" });
  if (String(body.city).length > 80 || String(body.state).length > 80 || String(body.notes ?? "").length > 1500 || String(body.restaurant_name).length > 120) return json(400, { error: "field_length_exceeded" });
  const gstin = String(body.gstin ?? "").trim().toUpperCase();
  if (gstin && !/^[0-9A-Z]{15}$/.test(gstin)) return json(400, { error: "invalid_gstin" });
  const details = [
    ["Owner", auth.user.user_metadata?.full_name || body.owner_name || "Not provided"],
    ["Email", auth.user.email],
    ["Mobile", phone],
    ["Restaurant", body.restaurant_name],
    ["City / State", String(body.city) + ", " + String(body.state)],
    ["Outlets", outlets],
    ["POS terminals", terminals],
    ["Plan requirement", body.plan_scope],
    ["Billing preference", body.billing_preference],
    ["Products", products.join(", ")],
    ["GSTIN", gstin || "Not provided"],
    ["Additional requirements", String(body.notes ?? "").slice(0, 1500) || "None"],
    ["Callback consent", "Yes"],
    ["Supabase owner ID", auth.user.id],
  ];
  const html = "<h2>New Funtastik POS purchase enquiry</h2><p>A verified owner requested a purchase-plan callback.</p><table cellpadding='7' cellspacing='0' border='1' style='border-collapse:collapse'>" +
    details.map(([label, value]) => "<tr><th align='left'>" + escapeHtml(label) + "</th><td>" + escapeHtml(value) + "</td></tr>").join("") +
    "</table><p>Please contact the owner to verify requirements and recommend the appropriate paid plan. No subscription or POS access has been activated by this enquiry.</p>";
  const response = await fetch("https://api.resend.com/emails", {
    method: "POST",
    headers: { Authorization: "Bearer " + resendKey, "Content-Type": "application/json" },
    body: JSON.stringify({
      from,
      to: ["support@funtastikpos.co.in"],
      reply_to: auth.user.email,
      subject: "Purchase plan callback — " + String(body.restaurant_name).slice(0, 100),
      html,
    }),
  });
  if (!response.ok) {
    const errorText = await response.text();
    console.error("Resend purchase enquiry failed:", response.status, errorText.slice(0, 500));
    return json(502, { error: "support_email_delivery_failed" });
  }
  const sent = await response.json();
  return json(200, { sent: true, email_id: sent.id });
});
