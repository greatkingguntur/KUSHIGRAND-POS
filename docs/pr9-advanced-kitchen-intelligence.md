# PR9 — Advanced Kitchen Intelligence

## Delivered
- Priority-ranked kitchen queue (1–5) with rush-order controls and immutable priority audit events.
- Station filtering continues to use the existing Master POS menu-item station routing configuration; item actions remain scoped to the routed station in the existing Kitchen POS.
- Preparation start/ready timestamps and generated preparation duration on each order item.
- Per-ticket estimated completion time with bounded 1–360 minute input.
- Delay indicators derived from ETA and active ticket state in the Kitchen POS.
- Kitchen workload counts, active rush/delayed tickets, and daily preparation metrics.
- Shared status transitions remain in the same restaurant-order records consumed by Waiter and Billing POS.
- Tenant-scoped RLS and role-checked security-definer RPCs; event history is read-only to authenticated clients.

## Operational notes
- ETA is staff-entered, not an AI prediction.
- Delay alerts are displayed in the Kitchen POS while a ticket is active and past its ETA; no push/SMS notification is sent.
- Ingredient availability warnings use the existing recipe and ingredient inventory tables; the Kitchen UI flags unavailable/low-stock recipe components where inventory is configured.
- Station routing is menu-item based, using the existing Master POS station mapping. One ticket may display items across multiple stations; this PR does not create independent physical KOT tickets or printer-specific station dispatch.
- Daily performance is grouped by UTC date. It is an operational metric, not a payroll or SLA report.
