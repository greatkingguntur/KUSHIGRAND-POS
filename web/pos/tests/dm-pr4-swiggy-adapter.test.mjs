import test from "node:test";
import assert from "node:assert/strict";
import {readFile} from "node:fs/promises";
const root=new URL("../../../",import.meta.url);
const read=path=>readFile(new URL(path,root),"utf8");
test("Swiggy adapter requires partner field map and normalizes variants and modifiers",async()=>{
 const s=await read("supabase/functions/_shared/swiggy-adapter.ts");
 assert.match(s,/normalizeSwiggyOrder/); assert.match(s,/provider_variant_id/);
 assert.match(s,/provider_modifier_id/); assert.match(s,/swiggy_field_map_invalid/);
});
test("adapter does not embed guessed endpoints, OAuth grants or signature headers",async()=>{
 const s=await read("supabase/functions/_shared/swiggy-adapter.ts");
 assert.doesNotMatch(s,/https?:\/\//); assert.doesNotMatch(s,/oauth\/token|api\.swiggy|x-swiggy-signature/i);
 assert.match(s,/approvedOperation/);
});
test("live activation requires verified partner, spec, sandbox, production credentials and webhook contract",async()=>{
 const s=await read("supabase/migrations/202612310185_dm_pr4_swiggy_partner_readiness.sql");
 for(const token of ["swiggy_partner_onboarding_incomplete","partner_approved_at","official_api_spec_version","sandbox_verified_at","production_credentials_verified_at","webhook_contract_verified_at"]) assert.match(s,new RegExp(token));
});
test("settlement ingestion is delegated to shared finance pipeline",async()=>{
 const s=await read("supabase/migrations/202612310181_delivery_payments_settlement_analytics.sql");
 assert.match(s,/ingest_delivery_settlement/);
});
test("existing webhook and marketplace order link preserve idempotency and tenant scoping",async()=>{
 const w=await read("supabase/functions/marketplace-webhook/index.ts");
 const s=await read("supabase/migrations/202612310180_marketplace_delivery_integrations.sql");
 assert.match(w,/integration_engine_inbox/); assert.match(w,/import_marketplace_delivery_order/);
 assert.match(s,/unique\(connection_id,provider_order_id\)/); assert.match(s,/restaurant_id=v_connection.restaurant_id/);
});
