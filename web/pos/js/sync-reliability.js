/**
 * Deterministic reliability primitives shared by Web POS sync adapters.
 * These helpers do not replace the durable SQLite outbox/inbox or the
 * server-side idempotency boundary; they define the retry and conflict rules
 * adapters must apply consistently.
 */

export const SYNC_MAX_ATTEMPTS = 8;
export const SYNC_BASE_BACKOFF_MS = 1_000;
export const SYNC_MAX_BACKOFF_MS = 15 * 60 * 1_000;

export function retryDelayMs(attempt, {
  baseDelayMs = SYNC_BASE_BACKOFF_MS,
  maxDelayMs = SYNC_MAX_BACKOFF_MS,
} = {}) {
  if (!Number.isSafeInteger(attempt) || attempt < 1) {
    throw new RangeError('attempt must be a positive safe integer');
  }
  if (!Number.isSafeInteger(baseDelayMs) || baseDelayMs < 1 ||
      !Number.isSafeInteger(maxDelayMs) || maxDelayMs < baseDelayMs) {
    throw new RangeError('retry delay bounds are invalid');
  }
  return Math.min(baseDelayMs * (2 ** Math.min(attempt - 1, 52)), maxDelayMs);
}

export function nextRetryState(event, error, nowMs, {
  maxAttempts = SYNC_MAX_ATTEMPTS,
  baseDelayMs = SYNC_BASE_BACKOFF_MS,
  maxDelayMs = SYNC_MAX_BACKOFF_MS,
} = {}) {
  if (!event || !Number.isSafeInteger(event.attemptCount) || event.attemptCount < 1) {
    throw new TypeError('event.attemptCount must be a positive safe integer');
  }
  if (!Number.isSafeInteger(nowMs) || nowMs < 0) {
    throw new RangeError('nowMs must be a non-negative safe integer');
  }
  const exhausted = event.attemptCount >= maxAttempts;
  return Object.freeze({
    status: exhausted ? 'failed' : 'pending',
    nextAttemptAt: exhausted ? null : nowMs + retryDelayMs(event.attemptCount, {
      baseDelayMs, maxDelayMs,
    }),
    lastError: String(error ?? 'Unknown synchronization failure').slice(0, 1000),
  });
}

/**
 * Resolve concurrent entity snapshots with a total, deterministic order.
 * Highest revision wins; then newest timestamp; then lexical sourceDeviceId.
 * The final tie-break prevents two replicas choosing different winners.
 * A delete is a normal snapshot and must carry its own revision.
 */
export function resolveSyncConflict(local, incoming) {
  for (const [name, value] of [['local', local], ['incoming', incoming]]) {
    if (!value || !Number.isSafeInteger(value.revision) || value.revision < 0 ||
        !Number.isSafeInteger(value.updatedAtMs) || value.updatedAtMs < 0 ||
        typeof value.sourceDeviceId !== 'string' || !value.sourceDeviceId.trim()) {
      throw new TypeError(`${name} conflict snapshot is invalid`);
    }
  }
  if (incoming.revision !== local.revision) {
    return incoming.revision > local.revision ? incoming : local;
  }
  if (incoming.updatedAtMs !== local.updatedAtMs) {
    return incoming.updatedAtMs > local.updatedAtMs ? incoming : local;
  }
  return incoming.sourceDeviceId.localeCompare(local.sourceDeviceId) > 0
    ? incoming : local;
}

/**
 * Idempotently accepts a durable event by source + key. Reuse of a key for
 * different content is a hard conflict, never an overwrite.
 */
export function acceptIdempotentEvent(store, event) {
  if (!(store instanceof Map)) throw new TypeError('store must be a Map');
  if (!event || typeof event.sourceDeviceId !== 'string' ||
      typeof event.idempotencyKey !== 'string' ||
      typeof event.fingerprint !== 'string' ||
      !event.sourceDeviceId.trim() || !event.idempotencyKey.trim() ||
      !event.fingerprint) {
    throw new TypeError('event identity and fingerprint are required');
  }
  const key = `${event.sourceDeviceId.trim()}:${event.idempotencyKey.trim()}`;
  const prior = store.get(key);
  if (prior) {
    if (prior.fingerprint !== event.fingerprint) {
      return Object.freeze({ accepted: false, duplicate: false, conflict: true });
    }
    return Object.freeze({ accepted: true, duplicate: true, conflict: false });
  }
  store.set(key, Object.freeze({ fingerprint: event.fingerprint }));
  return Object.freeze({ accepted: true, duplicate: false, conflict: false });
}
