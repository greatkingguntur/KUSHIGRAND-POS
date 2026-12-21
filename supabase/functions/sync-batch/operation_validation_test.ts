import { validateSyncOperation } from "./operation_validation.ts";

Deno.test("correlates malformed operation rejection with its valid idempotency key", () => {
  const result = validateSyncOperation({
    idempotency_key: "outbox-event-123", entity_type: "hotel_room",
    operation: "upsert", schema_version: 1, payload: { id: "room-1" },
  });
  if (result.valid) throw new Error("Expected malformed operation to be rejected");
  if (result.result.idempotency_key !== "outbox-event-123" || result.result.status !== "rejected") {
    throw new Error("Malformed rejection was not correlated with its outbox key");
  }
});

Deno.test("does not invent an idempotency key when the request omitted it", () => {
  const result = validateSyncOperation({
    entity_type: "hotel_room", entity_id: "room-1", operation: "upsert",
    schema_version: 1, payload: { id: "room-1" },
  });
  if (result.valid) throw new Error("Expected malformed operation to be rejected");
  if ("idempotency_key" in result.result) throw new Error("Unexpected idempotency key in rejection");
});

Deno.test("accepts a well-formed operation envelope", () => {
  const operation = { idempotency_key: "outbox-event-123", entity_type: "hotel_room",
    entity_id: "room-1", operation: "upsert", schema_version: 1, payload: { id: "room-1" } };
  const result = validateSyncOperation(operation);
  if (!result.valid || result.operation !== operation) throw new Error("Expected valid operation unchanged");
});
