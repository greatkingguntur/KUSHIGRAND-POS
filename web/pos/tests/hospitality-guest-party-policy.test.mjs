import test from "node:test";
import assert from "node:assert/strict";
import { validateGuestParty, normalizeGuestName } from "../js/hospitality-guest-party-policy.js";

test("guest party requires unique non-empty IDs and an included primary guest", () => {
  assert.deepEqual(validateGuestParty(["g1", "g2"], "g1"), { guestIds: ["g1", "g2"], primaryGuestId: "g1" });
  for (const args of [
    [[], "g1"], [["g1", "g1"], "g1"], [["g1"], "g2"], [["g1", ""], "g1"],
    [["g1", "g2"], "g1", 1], [null, "g1"]
  ]) assert.throws(() => validateGuestParty(...args), /Invalid guest party/);
});

test("guest names are trimmed, whitespace-normalized and bounded", () => {
  assert.equal(normalizeGuestName("  Ada   Lovelace "), "Ada Lovelace");
  assert.throws(() => normalizeGuestName("  "), /valid guest name/);
  assert.throws(() => normalizeGuestName("x".repeat(161)), /valid guest name/);
});