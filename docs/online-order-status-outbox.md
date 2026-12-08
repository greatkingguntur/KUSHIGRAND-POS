# Online-order status outbox

The Web POS requests a canonical status transition through
`public.request_online_order_status`. The RPC checks restaurant membership and
role, locks the order, validates the transition, and writes an idempotent outbox
command in the same transaction.

The order's confirmed status is **not** changed when a command is queued. A trusted
server-side partner adapter claims commands using
`public.claim_online_order_outbox`, checks the configured provider's approved
capabilities, translates the canonical target status to the documented provider
contract, and sends the request using server-side credentials. It then calls
`public.finish_online_order_outbox` using its worker lease.

Only a successful adapter delivery changes the canonical order status. Failed
attempts preserve the last confirmed status, use bounded exponential retry, and
move to a dead-letter state after eight attempts. Each attempt result is recorded
in the immutable online-order event history.

The RPCs do not implement provider HTTP calls, authentication headers, signatures,
or marketplace status semantics. Those are intentionally deferred until the
selected partner's approved sandbox documentation is available. A provider worker
must not send an action the configured partner/outlet does not support.

Worker RPCs are service-role-only. Never expose the service-role key in the
browser. Use a unique worker-instance identifier for each active worker lease and only
complete jobs leased to that exact identifier. Do not reuse an identifier across
concurrent worker instances.
