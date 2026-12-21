import test from 'node:test';
import assert from 'node:assert/strict';
import { readFile } from 'node:fs/promises';

const root=new URL('../../../',import.meta.url);
const migration=await readFile(new URL('supabase/migrations/202612310232_pr5_offline_recovery_sync_monitoring.sql',root),'utf8');
const dashboard=await readFile(new URL('BalajiProduct/sync-health-dashboard.js',root),'utf8');
const html=await readFile(new URL('BalajiProduct/dashboard.html',root),'utf8');

test('sync health snapshot exposes queue, connectivity, retry and last-success metrics',()=>{
 assert.match(migration,/last_successful_sync_at/);
 assert.match(migration,/retry_due/);
 assert.match(migration,/retry_scheduled/);
 assert.match(migration,/open_conflicts/);
});
test('conflict resolution is owner/manager-only, row-locked and audited',()=>{
 assert.match(migration,/has_restaurant_role\(v_conflict\.restaurant_id,array\['owner','manager'\]\)/);
 assert.match(migration,/for update/i);
 assert.match(migration,/offline_sync_conflict_resolved/);
 assert.match(migration,/keep_server','discard_local/);
});
test('web owner dashboard loads tenant-scoped health and conflict rows',()=>{
 assert.match(dashboard,/get_enterprise_health_snapshot/);
 assert.match(dashboard,/pos_offline_sync_conflicts/);
 assert.match(dashboard,/resolve_offline_sync_conflict/);
 assert.match(dashboard,/data-sync-conflicts/);
 assert.match(html,/sync-health-dashboard\.js/);
});
test('web conflict decisions require a reason and expose only safe server/local choices',()=>{
 assert.match(dashboard,/window\.prompt/);
 assert.match(dashboard,/keep_server/);
 assert.match(dashboard,/discard_local/);
 assert.doesNotMatch(dashboard,/service_role|service_role_key/i);
});
