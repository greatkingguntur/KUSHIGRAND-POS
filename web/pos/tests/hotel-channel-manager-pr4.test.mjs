import test from "node:test";
import assert from "node:assert/strict";
import { readFile } from "node:fs/promises";
import path from "node:path";
import { fileURLToPath } from "node:url";

const root=path.resolve(path.dirname(fileURLToPath(import.meta.url)),"../../..");

test("HCM-PR4 defines all three providers and required partner credential gates",async()=>{
 const adapter=await readFile(path.join(root,"supabase/functions/hotel-channel-manager/provider-adapters.ts"),"utf8");
 for(const provider of ["booking_com","expedia","agoda"]) assert.ok(adapter.includes(provider));
 assert.match(adapter,/authorizationRequired: true/);
 assert.match(adapter,/sandboxCertificationRequired: true/);
});

test("HCM-PR4 refuses live activation without authorization, sandbox certification and encrypted credentials",async()=>{
 const migration=await readFile(path.join(root,"supabase/migrations/202612310170_hotel_channel_provider_integrations.sql"),"utf8");
 assert.match(migration,/authorization_status<>'authorized'/);
 assert.match(migration,/sandbox_status<>'passed'/);
 assert.match(migration,/integration_credentials/);
 assert.match(migration,/hotel_channel_activate_live_connection/);
 assert.match(migration,/grant execute on function public\.hotel_channel_activate_live_connection\(uuid\) to service_role/);
});

test("HCM-PR4 records provider-specific sync attempts and typed failure categories",async()=>{
 const migration=await readFile(path.join(root,"supabase/migrations/202612310170_hotel_channel_provider_integrations.sql"),"utf8");
 for(const operation of ["health_check","reservation_pull","availability_push","rate_push","cancellation_push","modification_push"]) assert.ok(migration.includes(operation));
 for(const category of ["authentication","authorization","validation","rate_limit","timeout","provider_unavailable","mapping","unknown"]) assert.ok(migration.includes(category));
 assert.match(migration,/execution_mode in \('mock','sandbox','live'\)/);
});
