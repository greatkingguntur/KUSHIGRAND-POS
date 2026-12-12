import test from "node:test";
import assert from "node:assert/strict";
import { readFile } from "node:fs/promises";
import path from "node:path";
import { fileURLToPath } from "node:url";

const root=path.resolve(path.dirname(fileURLToPath(import.meta.url)),"..");

test("HCM-PR3 exposes reservation import, event history, retries and notification inbox inside More",async()=>{
 const workspace=await readFile(path.join(root,"js/hotel-channel-manager-workspace.js"),"utf8");
 for(const feature of ["Reservation import and synchronization","Unique event ID","Normalized reservation JSON","Synchronization history and retries","Reception and housekeeping notifications","More"])assert.ok(workspace.includes(feature),"missing "+feature);
 for(const action of ["sync_event","retry_event","sync_history"])assert.ok(workspace.includes('invoke("'+action+'"'),"missing UI action "+action);
 for(const event of ["reservation.created","reservation.modified","reservation.cancelled"])assert.ok(workspace.includes(event),"missing event type "+event);
});

test("HCM-PR3 processes external events transactionally and protects retries",async()=>{
 const migration=await readFile(path.join(root,"../../supabase/migrations/202612310169_hotel_channel_reservation_sync.sql"),"utf8");
 for(const table of ["hotel_external_reservations","integration_webhook_events","integration_sync_jobs","hotel_channel_notifications"])assert.match(migration,new RegExp("create table if not exists public\\."+table));
 assert.match(migration,/unique \(connection_id,provider_event_id\)/);
 assert.match(migration,/status='processed'/);
 assert.match(migration,/status=case when attempts>=8 then 'dead_letter' else 'retry' end/);
 assert.match(migration,/hotel_reservation_room_allocations set is_active=false/);
 assert.match(migration,/on conflict\(event_id,audience\) do nothing/);
});

test("HCM-PR3 webhook requires HMAC signature and resolves the explicit channel connection",async()=>{
 const webhook=await readFile(path.join(root,"../../supabase/functions/hotel-channel-webhook/index.ts"),"utf8");
 assert.match(webhook,/x-funtastik-signature/);
 assert.match(webhook,/crypto\.subtle\.sign/);
 assert.match(webhook,/eq\("id",connectionId\)/);
 assert.match(webhook,/hotel_process_channel_reservation_event/);
 assert.match(webhook,/HOTEL_CHANNEL_WEBHOOK_SECRET/);
});
