# Online-order event history

The Web POS order-details dialog displays a tenant-scoped, newest-first timeline from `public.online_order_events`.

The browser selects only event type, direction, processing state, timestamps and sanitized error fields. It does not fetch or render stored event payloads, customer contact details, authentication headers, signatures or partner request bodies.

The query is constrained by both the active `restaurant_id` and selected `order_id`; database row-level security remains authoritative. The UI limits history to the most recent 50 events. Event history is diagnostic context and does not itself prove that a partner accepted a command. A marketplace status is considered confirmed only after the trusted adapter records successful delivery through the outbox completion RPC.

Do not place secrets, raw authorization headers, full customer phone numbers or unnecessary personal data in event error fields. Provider-specific webhook verification and payload normalization must be implemented only against the approved partner's current documentation.