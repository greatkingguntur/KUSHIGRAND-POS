import test from 'node:test';
import assert from 'node:assert/strict';
import { readFile } from 'node:fs/promises';

const migration=await readFile(new URL('../../../supabase/migrations/202612310224_pr9_production_monitoring.sql',import.meta.url),'utf8');
const edge=await readFile(new URL('../../../supabase/functions/production-telemetry/index.ts',import.meta.url),'utf8');
const browser=await readFile(new URL('../js/production-monitoring.js',import.meta.url),'utf8');
const flutter=await readFile(new URL('../../../lib/services/production_telemetry.dart',import.meta.url),'utf8');

test('diagnostic storage is tenant-scoped and RLS protected',()=>{
 assert.match(migration,/enable row level security/i);
 assert.match(migration,/role in \('owner','manager'\)/i);
 assert.match(migration,/restaurant_id=production_diagnostic_events\.restaurant_id/i);
});
test('health snapshot is restricted to owner and manager and bounds its window',()=>{
 assert.match(migration,/production_health_snapshot/);
 assert.match(migration,/p_hours<1 or p_hours>168/);
 assert.match(migration,/has_restaurant_role\(p_restaurant_id,array\['owner','manager'\]\)/);
});
test('telemetry requires authenticated user and tenant membership',()=>{
 assert.match(edge,/auth\.getUser\(\)/);
 assert.match(edge,/restaurant_memberships/);
 assert.match(edge,/safe\(body\.message/);
 assert.doesNotMatch(edge,/stack_trace|access_token|refresh_token/);
});
test('browser monitor handles errors and unhandled promise rejections without raw stack upload',()=>{
 assert.match(browser,/addEventListener\("error"/);
 assert.match(browser,/addEventListener\("unhandledrejection"/);
 assert.match(browser,/production-telemetry/);
 assert.doesNotMatch(browser,/\.stack/);
});
test('Flutter monitor reports fatal framework and platform errors best-effort',()=>{
 assert.match(flutter,/FlutterError\.onError/);
 assert.match(flutter,/PlatformDispatcher\.instance\.onError/);
 assert.match(flutter,/production-telemetry/);
});
