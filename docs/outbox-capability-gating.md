# Outbox worker capability gate

The outbox claim RPC leases only commands whose exact restaurant/outlet has an active connection and a trusted capability record permitting that action.

- Order status commands require `updates_order_status` and the order's connection to match the capability record.
- Item availability commands require `updates_item_availability` and the mapped item's connection to match.
- Store availability commands require `updates_store_availability` and the requested outlet to match.

Commands without a matching active capability record remain unclaimed and visible as pending in the operations monitor. This is intentional fail-closed behavior: no worker may infer support from the presence of an outbox row or a UI control. The partner adapter must still implement the approved provider-specific endpoint, authentication, payload mapping, idempotency and response handling before claiming/dispatching the capability in production.

The claim RPC remains service-role-only and uses row locks with `SKIP LOCKED`. Never expose the service-role key to a browser or restaurant client.