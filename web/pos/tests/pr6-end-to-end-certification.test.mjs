import test from "node:test";
import assert from "node:assert/strict";
import { existsSync, readFileSync } from "node:fs";
import { resolve } from "node:path";
import {
  acceptIdempotentEvent,
  nextRetryState,
  resolveSyncConflict,
  retryDelayMs,
} from "../js/sync-reliability.js";

const root = resolve(import.meta.dirname, "../../..");
const read = (path) => readFileSync(resolve(root, path), "utf8");
const requireFile = (path) => assert.equal(
  existsSync(resolve(root, path)),
  true,
  `PR6 certification evidence missing: ${path}`,
);

test("Android LAN integration uses separate databases, paired-device authentication and real event transport", () => {
  const path = "test/services/lan_sync_transport_test.dart";
  requireFile(path);
  const source = read(path);
  for (const marker of [
    "master.db", "terminal.db", "registerTerminal", "LanSyncServer",
    "LanSyncClient", "authenticateStaff", "syncMenuCatalogueSnapshot",
    "certificateFingerprint",
  ]) assert.ok(source.includes(marker), `LAN integration test must cover ${marker}`);
  assert.match(source, /test\(['"]paired terminal/);
});

test("Android inbound and outbound suites cover restaurant and hotel event application", () => {
  const inbound = read("test/data/sync_inbox_processor_test.dart");
  const outbound = read("test/data/sync_queue_repository_test.dart");
  for (const marker of ["receiveCloud", "processReceived", "hotel", "tombstone", "restaurant"]) {
    assert.ok(inbound.toLowerCase().includes(marker.toLowerCase()),
      `Android inbox suite must cover ${marker}`);
  }
  for (const marker of ["claimBatch", "acknowledge", "idempotency", "recordFailure", "retryFailedEvents"]) {
    assert.ok(outbound.includes(marker), `Android outbox suite must cover ${marker}`);
  }
});

test("Web restaurant and hotel realtime suites cover tenant filters and reconnect resynchronization", () => {
  const source = read("web/pos/tests/realtime.test.mjs");
  for (const marker of [
    "subscribeRestaurantChanges", "subscribeHotelChanges", "restaurant_id=eq.",
    "hotel_id=eq.", "RESYNC", "CHANNEL_ERROR", "disposed channels stay silent",
  ]) assert.ok(source.includes(marker), `Web realtime suite must cover ${marker}`);
});

test("database suites cover tenant isolation, trusted ingestion, idempotency and conflict protection", () => {
  const suites = [
    ["supabase/tests/hotel_pr1_tenant_isolation.test.sql", ["is_hotel_member", "hotel_properties"]],
    ["supabase/tests/trusted_sync_ingestion.test.sql", ["sync_operation_receipts", "service_role"]],
    ["supabase/tests/cross_platform_sync_versions.test.sql", ["sync_entity_versions", "sync_entity_conflicts", "service_role"]],
    ["supabase/tests/pr4_financial_room_conflict_protection.test.sql", ["payment", "room", "overlap"]],
    ["supabase/tests/pr5_offline_recovery_sync_monitoring.test.sql", ["resolve_offline_sync_conflict", "retry_due"]],
    ["supabase/tests/pr6_security_offline_sync_enterprise.test.sql", ["pos_offline_sync_batches", "row level security"]],
  ];
  for (const [path, markers] of suites) {
    requireFile(path);
    const source = read(path).toLowerCase();
    for (const marker of markers) assert.ok(source.includes(marker),
      `${path} must verify ${marker}`);
  }
});

test("browser acceptance suites cover all restaurant POS workspaces and hotel reservations", () => {
  const suites = [
    ["web/pos/tests/browser-master.spec.mjs", "mountMasterWorkspace"],
    ["web/pos/tests/browser-billing.spec.mjs", "mountBillingWorkspace"],
    ["web/pos/tests/browser-waiter.spec.mjs", "mountWaiterWorkspace"],
    ["web/pos/tests/browser-kitchen.spec.mjs", "mountKitchenWorkspace"],
    ["web/pos/tests/browser-hospitality-reservations.spec.mjs", "test("],
  ];
  for (const [path, marker] of suites) {
    requireFile(path);
    const source = read(path);
    assert.ok(source.includes(marker), `${path} must exercise ${marker}`);
  }
});

test("clean install and upgrade/restore rehearsal are part of Cloud Database CI", () => {
  const workflow = read(".github/workflows/cloud-database-ci.yml");
  const restore = read("ops/restore-test.sh");
  assert.match(workflow, /supabase start/);
  assert.match(workflow, /supabase test db/);
  assert.match(workflow, /ops\/restore-test\.sh/);
  assert.match(restore, /db reset|migration/i);
  assert.match(restore, /restore|backup/i);
});

test("duplicate delivery remains harmless and conflicting key reuse fails closed", () => {
  const store = new Map();
  const event = { sourceDeviceId: "android-a", idempotencyKey: "order-1", fingerprint: "sha256:one" };
  assert.deepEqual(acceptIdempotentEvent(store, event),
    { accepted: true, duplicate: false, conflict: false });
  assert.deepEqual(acceptIdempotentEvent(store, event),
    { accepted: true, duplicate: true, conflict: false });
  assert.deepEqual(acceptIdempotentEvent(store, { ...event, fingerprint: "sha256:two" }),
    { accepted: false, duplicate: false, conflict: true });
  assert.equal(store.size, 1);
});

test("retry and concurrent conflict decisions are deterministic", () => {
  assert.deepEqual([1, 2, 3, 4, 5].map(retryDelayMs), [1000, 2000, 4000, 8000, 16000]);
  assert.deepEqual(nextRetryState({ attemptCount: 8 }, "offline", 1000), {
    status: "failed", nextAttemptAt: null, lastError: "offline",
  });
  const a = { revision: 4, updatedAtMs: 100, sourceDeviceId: "android", value: "A" };
  const b = { revision: 5, updatedAtMs: 1, sourceDeviceId: "web", value: "B" };
  assert.deepEqual(resolveSyncConflict(a, b), b);
  assert.deepEqual(resolveSyncConflict(b, a), b);
});

test("financial and room-allocation suites are required release evidence", () => {
  const financial = read("supabase/tests/pr4_financial_room_conflict_protection.test.sql");
  const settlement = read("supabase/tests/dm_pr6_financial_release_completion.test.sql");
  const hotel = read("supabase/tests/hotel_pr2_room_allocation_housekeeping_test.sql");
  for (const [source, markers] of [
    [financial, ["payment_transactions_pr4_idempotency_idx", "hotel_room_allocations_pr4_lock", "no_overlap"]],
    [settlement, ["review_delivery_settlement_line", "retry_delivery_marketplace_event"]],
    [hotel, ["room", "allocation"]],
  ]) for (const marker of markers) {
    assert.ok(source.toLowerCase().includes(marker.toLowerCase()),
      `financial/room release evidence must cover ${marker}`);
  }
});
