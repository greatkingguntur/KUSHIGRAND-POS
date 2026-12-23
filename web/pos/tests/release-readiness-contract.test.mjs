import test from "node:test";
import assert from "node:assert/strict";
import { existsSync, readFileSync } from "node:fs";
import { resolve } from "node:path";

const root = resolve(import.meta.dirname, "../../..");
const read = (path) => readFileSync(resolve(root, path), "utf8");
const exists = (path) => assert.equal(
  existsSync(resolve(root, path)),
  true,
  `Required release verification suite is missing: ${path}`,
);

test("release gate includes Master, Billing, Waiter and Kitchen browser acceptance suites", () => {
  const suites = [
    ["web/pos/tests/browser-master.spec.mjs", "mountMasterWorkspace"],
    ["web/pos/tests/browser-billing.spec.mjs", "mountBillingWorkspace"],
    ["web/pos/tests/browser-waiter.spec.mjs", "mountWaiterWorkspace"],
    ["web/pos/tests/browser-kitchen.spec.mjs", "mountKitchenWorkspace"],
  ];
  for (const [path, marker] of suites) {
    exists(path);
    const source = read(path);
    assert.match(source, /test\s*\(/, `${path} must contain executable browser tests`);
    assert.ok(source.includes(marker), `${path} must exercise ${marker}`);
  }
});

test("release gate includes Hotel operations and financial lifecycle coverage", () => {
  const suites = [
    "web/pos/tests/browser-hospitality-reservations.spec.mjs",
    "web/pos/tests/hospitality-housekeeping-policy.test.mjs",
    "web/pos/tests/hospitality-permissions-policy.test.mjs",
    "web/pos/tests/hospitality-checkout-policy.test.mjs",
    "web/pos/tests/hospitality-folio-settlement-policy.test.mjs",
    "web/pos/tests/hotel-inventory-workspace.test.mjs",
  ];
  for (const path of suites) {
    exists(path);
    assert.match(read(path), /test\s*\(/, `${path} must contain executable tests`);
  }
});

test("release gate includes Android sync recovery, transport, role and membership tests", () => {
  const suites = [
    "test/data/sync_recovery_repository_test.dart",
    "test/data/sync_inbox_processor_test.dart",
    "test/data/sync_queue_repository_test.dart",
    "test/services/lan_sync_transport_test.dart",
    "test/services/cloud_restaurant_membership_test.dart",
    "test/services/cloud_pos_device_enrollment_service_test.dart",
    "test/platform/pos_platform_test.dart",
  ];
  for (const path of suites) {
    exists(path);
    assert.match(read(path), /\btest\s*\(/, `${path} must contain Dart tests`);
  }
});

test("release gate includes database tenant isolation, trusted sync and Hotel verification", () => {
  const suites = [
    "supabase/tests/hotel_pr1_tenant_isolation.test.sql",
    "supabase/tests/pos_device_credentials.test.sql",
    "supabase/tests/trusted_sync_ingestion.test.sql",
    "supabase/tests/sync_contract_pr4.test.sql",
    "supabase/tests/sync_contract_pr5.test.sql",
    "supabase/tests/hospitality_checkout_settlement.test.sql",
    "supabase/tests/hotel_pr6e_linen_replenishment_test.sql",
  ];
  for (const path of suites) exists(path);
});

test("all five requested CI workflows remain pull-request gates", () => {
  const workflows = [
    [".github/workflows/cloud-database-ci.yml", "Cloud Database CI"],
    [".github/workflows/flutter-ci.yml", "Flutter CI"],
    [".github/workflows/website-auth-payment-e2e.yml", "Website Auth and Free Access E2E"],
    [".github/workflows/publish-public-pages.yml", "Publish Funtastik public pages"],
    [".github/workflows/web-pos-ci.yml", "Web POS CI"],
  ];
  for (const [path, name] of workflows) {
    exists(path);
    const source = read(path);
    assert.ok(source.startsWith(`name: ${name}`), `${path} must retain workflow name ${name}`);
    assert.match(source, /pull_request\s*:/, `${path} must run for pull requests`);
  }
});

test("Android artifact workflow builds one unified Funtastik POS APK after successful main Flutter CI", () => {
  const path = ".github/workflows/android-apk-artifact.yml";
  exists(path);
  const source = read(path);
  assert.ok(source.includes("funtastik-pos.apk"), "Android artifact workflow must publish one Funtastik POS APK");
  assert.doesNotMatch(source, /funtastik-(master|billing|waiter|kitchen|hotel)-pos\\.apk/);
  assert.match(source, /workflow_run:/);
  assert.match(source, /workflows:\\s*\\[Flutter CI\\]/);
  assert.match(source, /conclusion == 'success'/);
  assert.match(source, /actions\\/upload-artifact@/);
});
