export type SyncOperationValidation =
  | { valid: true; operation: Record<string, unknown> }
  | { valid: false; result: Record<string, unknown> };

/// Correlates malformed operations with their outbox key whenever possible.
/// Without the key, a terminal cannot settle the exact rejected queue record.
export function validateSyncOperation(item: unknown): SyncOperationValidation {
  if (!item || typeof item !== "object" || Array.isArray(item)) {
    return { valid: false, result: { status: "rejected", error: "invalid_operation" } };
  }
  const op = item as Record<string, unknown>;
  const requiredStrings = ["idempotency_key", "entity_type", "entity_id", "operation"];
  if (requiredStrings.some((key) => typeof op[key] !== "string") ||
      !Number.isInteger(op.schema_version) || !op.payload ||
      typeof op.payload !== "object" || Array.isArray(op.payload)) {
    return {
      valid: false,
      result: {
        status: "rejected",
        ...(typeof op.idempotency_key === "string"
          ? { idempotency_key: op.idempotency_key }
          : {}),
        error: "invalid_operation",
      },
    };
  }
  return { valid: true, operation: op };
}
