import test from "node:test";
import assert from "node:assert/strict";
import { readFile } from "node:fs/promises";
import path from "node:path";
import { fileURLToPath } from "node:url";

const root=path.resolve(path.dirname(fileURLToPath(import.meta.url)),"../../..");

test("HCM-PR6 exposes tenant-scoped ADR, RevPAR and occupancy analytics",async()=>{
 const migration=await readFile(path.join(root,"supabase/migrations/202612310172_hotel_channel_revenue_intelligence.sql"),"utf8");
 for(const token of ["hotel_channel_revenue_intelligence","room_nights","occupancy_percent","'adr'","'revpar'","'room_revenue'"]) assert.ok(migration.includes(token),token);
 assert.match(migration,/where r\.hotel_id=p_hotel_id/);
 assert.match(migration,/p_to_date-p_from_date > 365/);
});

test("HCM-PR6 reconciles folio payments separately and labels forecasts as estimates",async()=>{
 const migration=await readFile(path.join(root,"supabase/migrations/202612310172_hotel_channel_revenue_intelligence.sql"),"utf8");
 assert.match(migration,/hotel_guest_folio_payments/);
 assert.match(migration,/hotel_guest_folio_charges/);
 assert.match(migration,/'collected_payments'/);
 assert.match(migration,/'folio_outstanding'/);
 assert.match(migration,/'classification','estimate'/);
 assert.match(migration,/'rate_recommendation'/);
});

test("HCM-PR6 is exposed only through the authorized channel manager Edge Function and report UI",async()=>{
 const endpoint=await readFile(path.join(root,"supabase/functions/hotel-channel-manager/index.ts"),"utf8");
 const workspace=await readFile(path.join(root,"web/pos/js/hotel-channel-manager-workspace.js"),"utf8");
 assert.match(endpoint,/has_hotel_admin_access/);
 assert.match(endpoint,/action === "revenue_intelligence"/);
 assert.match(endpoint,/hotel_channel_revenue_intelligence/);
 assert.match(workspace,/Revenue intelligence and forecast/);
 assert.match(workspace,/Export report CSV/);
 assert.match(workspace,/estimated occupancy/);
});
