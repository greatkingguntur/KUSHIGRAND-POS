import test from "node:test";
import assert from "node:assert/strict";
import { readFileSync, existsSync } from "node:fs";
import { resolve } from "node:path";

const root = resolve(import.meta.dirname, "../../..");
const read = (path) => readFileSync(resolve(root, path), "utf8");
const exists = (path) => assert.equal(existsSync(resolve(root, path)), true, `Missing release evidence: ${path}`);

test("Android-to-Web and Web-to-Android sync have executable regression coverage", () => {
  const androidInbound = "test/data/sync_inbox_processor_test.dart";
  const androidOutbound = "test/data/sync_queue_repository_test.dart";
  const cloudFeed = "test/data/sync_recovery_repository_test.dart";
  const webRealtime = "web/pos/tests/realtime.test.mjs";
  for (const path of [androidInbound, androidOutbound, cloudFeed, webRealtime]) exists(path);

  const inbound = read(androidInbound);
  assert.match(inbound, /receiveCloud/);
  assert.match(inbound, /processReceived/);
  assert.match(inbound, /queues Android menu category and item writes for cloud sync/);
  const outbound = read(androidOutbound);
  assert.match(outbound, /idempotency/i);
  assert.match(outbound, /sync_queue/);
  assert.match(read(cloudFeed), /retryDeadLetter|dead-letter/i);
  assert.match(read(webRealtime), /subscribe|channel|postgres_changes/i);
});

test("payroll release coverage guards calculation, validation and duplicate prevention", () => {
  const migration = read("supabase/migrations/202612310156_payroll_calculation_engine.sql");
  const payrollSql = read("supabase/tests/payroll_calculation_engine.test.sql");
  const releaseSql = read("supabase/tests/pr10_cross_platform_release.test.sql");
  assert.match(migration, /unique\s*\(restaurant_id,period_start,period_end\)/i);
  assert.match(migration, /unique\s*\(restaurant_id,payroll_run_id,employee_salary_profile_id\)/i);
  assert.match(migration, /on conflict\s*\(restaurant_id,period_start,period_end\)\s*do nothing/i);
  assert.match(migration, /delete from public\.payroll_calculation_items/i);
  assert.match(payrollSql, /calculate_payroll_run/);
  assert.match(releaseSql, /only one payroll run for an exact period/);
  assert.match(releaseSql, /only one calculation item per tenant payroll run/);
});

test("release security gate covers role permissions and tenant-scoped database policies", () => {
  const roleTests = [
    "web/pos/tests/hospitality-permissions-policy.test.mjs",
    "web/pos/tests/auth-policy.test.mjs",
    "test/services/cloud_restaurant_membership_test.dart",
    "test/services/cloud_pos_device_enrollment_service_test.dart",
  ];
  for (const path of roleTests) {
    exists(path);
    assert.match(read(path), /test\s*\(/, `${path} must contain executable tests`);
  }
  const sql = read("supabase/tests/pr10_cross_platform_release.test.sql");
  assert.match(sql, /row-level security/i);
  assert.match(sql, /tenant-scoped/i);
  assert.match(sql, /trusted service role/i);
});

test("production release gate retains all five required PR workflows", () => {
  const workflows = [
    [".github/workflows/cloud-database-ci.yml", "Cloud Database CI"],
    [".github/workflows/flutter-ci.yml", "Flutter CI"],
    [".github/workflows/website-auth-payment-e2e.yml", "Website Auth and Free Access E2E"],
    [".github/workflows/publish-public-pages.yml", "Publish Funtastik public pages"],
    [".github/workflows/web-pos-ci.yml", "Web POS CI"],
  ];
  for (const [path, name] of workflows) {
    const source = read(path);
    assert.ok(source.startsWith(`name: ${name}`), `${path} must retain its workflow name`);
    assert.match(source, /pull_request\s*:/, `${path} must gate pull requests`);
  }
  assert.match(read(".github/workflows/publish-public-pages.yml"), /main/);
});
