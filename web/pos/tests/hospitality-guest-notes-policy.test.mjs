import test from "node:test";
import assert from "node:assert/strict";
import { normalizeGuestNotes } from "../js/hospitality-guest-notes-policy.js";

test("guest notes are trimmed and empty notes become null", () => {
  assert.equal(normalizeGuestNotes("  Quiet room please  "), "Quiet room please");
  assert.equal(normalizeGuestNotes("   "), null);
  assert.equal(normalizeGuestNotes(null), null);
});

test("guest notes are bounded and text-only", () => {
  assert.throws(() => normalizeGuestNotes("x".repeat(1001)), /1,000 characters/);
  assert.throws(() => normalizeGuestNotes({ note: "x" }), /must be text/);
});
