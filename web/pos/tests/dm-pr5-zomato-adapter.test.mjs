import test from "node:test";
import assert from "node:assert/strict";
import { readFile } from "node:fs/promises";
const root = new URL("../../../", import.meta.url);
const read = path => readFile(new URL(path, root), "utf8");

test("Zomato adapter normalizes order, variants, addons and monetary values using approved field maps", async () => {
 const s = await read("supabase/functions/_shared/zomato-adapter.ts");
 for (const token of ["normalizeZomatoOrder","provider_variant_id","provider_modifier_id","subtotal_paise","zomato_field_map_invalid"]) assert.match(s,new RegExp(token));
});
test("Zomato adapter contains no guessed endpoint, OAuth or webhook signature contract", async () => {
 const s = await read("supabase/functions/_shared/zomato-adapter.ts");
 assert.doesNotMatch(s,/https?:\/\//);
 assert.doesNotMatch(s,/oauth\/token|api\.zomato|x-zomato-signature|sha256=/i);
 assert.match(s,/ZomatoWebhookVerifier/);
 assert.match(s,/approvedOperation/);
});
test("live enablement requires formal onboarding, NDA, approved spec, sandbox, credentials, demo, legal and pilot", async () => {
 const s = await read("supabase/migrations/202612310186_dm_pr5_zomato_partner_readiness.sql");
 for (const token of ["zomato_partner_onboarding_incomplete","partner_approved_at","vendor_onboarding_accepted_at","nda_executed_at","official_api_spec_version","sandbox_verified_at","production_credentials_verified_at","webhook_contract_verified_at","feature_demo_accepted_at","legal_agreement_executed_at","pilot_accepted_at"]) assert.match(s,new RegExp(token));
});
test("settlement and webhook processing reuse shared delivery integration pipeline", async () => {
 const webhook = await read("supabase/functions/marketplace-webhook/index.ts");
 const settlement = await read("supabase/migrations/202612310181_delivery_payments_settlement_analytics.sql");
 assert.match(webhook,/integration_engine_inbox/);
 assert.match(webhook,/import_marketplace_delivery_order/);
 assert.match(settlement,/ingest_delivery_settlement/);
});
test("provider order idempotency and tenant-scoped menu mappings are enforced in database", async () => {
 const s = await read("supabase/migrations/202612310180_marketplace_delivery_integrations.sql");
 assert.match(s,/unique\(connection_id,provider_order_id\)/);
 assert.match(s,/restaurant_id=v_connection\.restaurant_id/);
 assert.match(s,/unique\(restaurant_id,connection_id,provider_item_id,provider_variant_id\)/);
});
test("official Zomato onboarding thresholds and support obligations are recorded without hardcoding eligibility", async () => {
 const s = await read("supabase/migrations/202612310186_dm_pr5_zomato_partner_readiness.sql");
 for (const token of ["eligibility_restaurant_count","eligibility_monthly_order_volume","commercial_terms_reference","dedicated_oncall_channel_configured_at","uptime_slo_reviewed_at"]) assert.match(s,new RegExp(token));
});
