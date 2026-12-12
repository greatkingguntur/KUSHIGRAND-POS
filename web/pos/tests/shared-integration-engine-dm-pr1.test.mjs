import test from "node:test";
import assert from "node:assert/strict";
import { readFile } from "node:fs/promises";

const migration = await readFile(new URL("../../../supabase/migrations/202612310182_shared_integration_engine_delivery.sql", import.meta.url), "utf8");
const adapter = await readFile(new URL("../../../supabase/functions/_shared/integration-engine/provider-adapters.ts", import.meta.url), "utf8");
const marketplaceWebhook = await readFile(new URL("../../../supabase/functions/marketplace-webhook/index.ts", import.meta.url), "utf8");
const hotelWebhook = await readFile(new URL("../../../supabase/functions/hotel-channel-webhook/index.ts", import.meta.url), "utf8");
const admin = await readFile(new URL("../../../supabase/functions/integration-engine-admin/index.ts", import.meta.url), "utf8");

test("one shared tenant-aware integration registry and encrypted credential vault", () => {
  assert.match(migration, /integration_engine_connections/);
  assert.match(migration, /integration_engine_credentials/);
  assert.match(migration, /ciphertext text not null/);
  assert.match(migration, /tenant_kind,tenant_id,connection_ref/);
  assert.match(migration, /integration_engine_mirror_hotel_credentials/);
});
test("common inbox/outbox provide versioning, idempotency and worker claims", () => {
  assert.match(migration, /unique\(connection_ref,provider_event_id\)/);
  assert.match(migration, /event_version integer not null/);
  assert.match(migration, /integration_engine_claim_inbox/);
  assert.match(migration, /integration_engine_claim_outbox/);
  assert.match(migration, /for update skip locked/i);
});
test("bounded retry, dead-letter and circuit-breaker recovery exist", () => {
  assert.match(migration, /attempts>=8/);
  assert.match(migration, /failure_count\+1>=5/);
  assert.match(migration, /state='half_open'/);
});
test("delivery provider contracts do not claim Swiggy/Zomato live activation", () => {
  assert.match(adapter, /swiggy/);
  assert.match(adapter, /zomato/);
  assert.match(adapter, /funtastik_direct/);
  assert.match(adapter, /liveActivationAllowed:false/);
  assert.match(adapter, /class MockDeliveryAdapter/);
});
test("hotel and marketplace webhooks share the same verified inbox", () => {
  assert.match(marketplaceWebhook, /integration_engine_inbox/);
  assert.match(marketplaceWebhook, /signature_verified: true/);
  assert.match(hotelWebhook, /integration_engine_inbox/);
  assert.match(hotelWebhook, /signature_verified:true/);
});
test("delivery credentials are encrypted server-side and never returned", () => {
  assert.match(admin, /AES-GCM/);
  assert.match(admin, /INTEGRATION_CREDENTIALS_ENCRYPTION_KEY/);
  assert.match(admin, /integration_engine_credentials/);
  assert.doesNotMatch(admin, /credentials\s*:\s*credentials/);
});
