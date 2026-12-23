import test from "node:test";
import assert from "node:assert/strict";
import { readFile } from "node:fs/promises";
import path from "node:path";
import { fileURLToPath } from "node:url";

const root = path.resolve(path.dirname(fileURLToPath(import.meta.url)), "../../..");

test("PR11 persists idempotent tenant-bound OTA rate publication jobs", async () => {
  const migration = await readFile(path.join(root, "supabase/migrations/202612310252_pr11_channel_rate_delivery_queue.sql"), "utf8");
  assert.match(migration, /create table if not exists public\.hotel_channel_rate_jobs/);
  assert.match(migration, /unique \(connection_id, tariff_id, stay_date\)/);
  assert.match(migration, /references public\.hotel_channel_connections\(hotel_id, id\)/);
  assert.match(migration, /references public\.hotel_tariffs\(hotel_id, id\)/);
  assert.match(migration, /enable row level security/);
  assert.match(migration, /revoke all on public\.hotel_channel_rate_jobs from anon, authenticated/);
});

test("PR11 queues outbound rate changes and exposes tenant-scoped recovery actions", async () => {
  const edge = await readFile(path.join(root, "supabase/functions/hotel-channel-manager/index.ts"), "utf8");
  assert.match(edge, /from\("hotel_channel_rate_jobs"\)\.upsert\(outboundRows/);
  assert.match(edge, /action === "rate_queue"/);
  assert.match(edge, /action === "retry_rate"/);
  assert.match(edge, /eq\("hotel_id",property\.id\)/);
  assert.match(edge, /This does not publish to the OTA yet/);
});

test("PR11 prevents direct live activation and requires the server-side certification gate", async () => {
  const edge = await readFile(path.join(root, "supabase/functions/hotel-channel-manager/index.ts"), "utf8");
  assert.match(edge, /mode === "live".*return json/);
  assert.match(edge, /action === "activate_live"/);
  assert.match(edge, /hotel_channel_activate_live_connection/);
});

test("PR11 native Channel Manager exposes secure credentials, mappings and rate recovery", async () => {
  const page = await readFile(path.join(root, "lib/pages/hotel_channel_manager_page.dart"), "utf8");
  for (const feature of ["Save encrypted credentials", "Map rooms", "Map rates", "Rate calendar", "Rate publication queue", "Activate live"]) {
    assert.ok(page.includes(feature), "missing native workflow: " + feature);
  }
});
