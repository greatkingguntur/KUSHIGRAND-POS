import test from "node:test";
import assert from "node:assert/strict";
import { readFile } from "node:fs/promises";
import path from "node:path";
import { fileURLToPath } from "node:url";

const root=path.resolve(path.dirname(fileURLToPath(import.meta.url)),"../../..");

test("HCM-PR5 serializes room-type capacity checks for every occupied night",async()=>{
 const migration=await readFile(path.join(root,"supabase/migrations/202612310171_hotel_channel_double_booking_reconciliation.sql"),"utf8");
 assert.match(migration,/pg_advisory_xact_lock/);
 assert.match(migration,/hotel_lock_and_check_room_type_inventory/);
 assert.match(migration,/generate_series\(new\.check_in_date,new\.check_out_date-1/);
 assert.match(migration,/v_reserved>v_capacity/);
 assert.match(migration,/hotel_reservation_inventory_capacity_guard/);
});

test("HCM-PR5 creates idempotent availability work and exponential retry",async()=>{
 const migration=await readFile(path.join(root,"supabase/migrations/202612310171_hotel_channel_double_booking_reconciliation.sql"),"utf8");
 assert.match(migration,/unique\(connection_id,room_type_id,stay_date\)/);
 assert.match(migration,/on conflict\(connection_id,room_type_id,stay_date\) do update set status='queued'/);
 assert.match(migration,/for update skip locked/);
 assert.match(migration,/make_interval\(secs=>least\(21600,30\*\(2\^least\(attempts,9\)\)::integer\)\)/);
});

test("HCM-PR5 exposes reconciliation and admin recovery without making mock connections live",async()=>{
 const endpoint=await readFile(path.join(root,"supabase/functions/hotel-channel-manager/index.ts"),"utf8");
 const workspace=await readFile(path.join(root,"web/pos/js/hotel-channel-manager-workspace.js"),"utf8");
 for(const action of ["reconcile_inventory","inventory_conflicts","availability_queue","retry_availability","resolve_conflict"]) assert.ok(endpoint.includes(action));
 assert.match(workspace,/Inventory reconciliation and conflict recovery/);
 assert.match(workspace,/Mark resolved/);
 assert.match(workspace,/Requeue/);
 assert.match(endpoint,/connection_mode !== "mock"/);
});
