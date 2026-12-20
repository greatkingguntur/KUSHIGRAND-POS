import test from 'node:test';
import assert from 'node:assert/strict';
import {
  acceptIdempotentEvent,
  nextRetryState,
  resolveSyncConflict,
  retryDelayMs,
  SYNC_MAX_BACKOFF_MS,
  SYNC_MAX_ATTEMPTS,
} from '../js/sync-reliability.js';

test('retry uses exponential backoff and caps at fifteen minutes', () => {
  assert.deepEqual(
    Array.from({ length: 6 }, (_, i) => retryDelayMs(i + 1)),
    [1_000, 2_000, 4_000, 8_000, 16_000, 32_000],
  );
  assert.equal(retryDelayMs(30), SYNC_MAX_BACKOFF_MS);
  assert.throws(() => retryDelayMs(0), RangeError);
});

test('retry state dead-letters only after the configured final attempt', () => {
  assert.deepEqual(nextRetryState({ attemptCount: 2 }, 'wifi lost', 10_000), {
    status: 'pending', nextAttemptAt: 12_000, lastError: 'wifi lost',
  });
  assert.deepEqual(nextRetryState({ attemptCount: SYNC_MAX_ATTEMPTS }, 'offline', 10_000), {
    status: 'failed', nextAttemptAt: null, lastError: 'offline',
  });
});

test('conflict resolution is deterministic for both replicas', () => {
  const local = { revision: 7, updatedAtMs: 100, sourceDeviceId: 'android-a', value: 'A' };
  const incoming = { revision: 7, updatedAtMs: 100, sourceDeviceId: 'web-b', value: 'B' };
  assert.equal(resolveSyncConflict(local, incoming), incoming);
  assert.equal(resolveSyncConflict(incoming, local), incoming);
  const higherRevision = { ...incoming, revision: 8 };
  assert.deepEqual(resolveSyncConflict(local, higherRevision), higherRevision);
  assert.deepEqual(resolveSyncConflict(higherRevision, local), higherRevision);
});

test('higher revision wins before timestamps and device tie-breaks', () => {
  const old = { revision: 3, updatedAtMs: 9999, sourceDeviceId: 'z', value: 'old' };
  const newer = { revision: 4, updatedAtMs: 1, sourceDeviceId: 'a', value: 'new' };
  assert.equal(resolveSyncConflict(old, newer), newer);
});

test('same idempotency key and fingerprint is a harmless duplicate', () => {
  const store = new Map();
  const event = { sourceDeviceId: 'terminal-1', idempotencyKey: 'order-9', fingerprint: 'sha256:abc' };
  assert.deepEqual(acceptIdempotentEvent(store, event),
    { accepted: true, duplicate: false, conflict: false });
  assert.deepEqual(acceptIdempotentEvent(store, event),
    { accepted: true, duplicate: true, conflict: false });
});

test('reusing an idempotency key for different content is rejected', () => {
  const store = new Map();
  acceptIdempotentEvent(store, {
    sourceDeviceId: 'terminal-1', idempotencyKey: 'bill-9', fingerprint: 'sha256:first',
  });
  assert.deepEqual(acceptIdempotentEvent(store, {
    sourceDeviceId: 'terminal-1', idempotencyKey: 'bill-9', fingerprint: 'sha256:changed',
  }), { accepted: false, duplicate: false, conflict: true });
});

test('10,000 queued events retain unique identities through retry/replay', () => {
  const store = new Map();
  for (let i = 0; i < 10_000; i += 1) {
    const event = {
      sourceDeviceId: i % 2 ? 'android-terminal' : 'web-terminal',
      idempotencyKey: `event-${i}`,
      fingerprint: `payload-${i}`,
    };
    assert.equal(acceptIdempotentEvent(store, event).accepted, true);
  }
  assert.equal(store.size, 10_000);
  for (let i = 0; i < 10_000; i += 1) {
    const event = {
      sourceDeviceId: i % 2 ? 'android-terminal' : 'web-terminal',
      idempotencyKey: `event-${i}`,
      fingerprint: `payload-${i}`,
    };
    const replay = acceptIdempotentEvent(store, event);
    assert.equal(replay.duplicate, true);
    assert.equal(replay.conflict, false);
  }
  assert.equal(store.size, 10_000);
});

test('invalid snapshots and idempotency records fail closed', () => {
  assert.throws(() => resolveSyncConflict({}, {}), TypeError);
  assert.throws(() => acceptIdempotentEvent(new Map(), { sourceDeviceId: 'x' }), TypeError);
});
