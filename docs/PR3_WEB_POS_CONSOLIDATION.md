# PR3 — Website and Web POS consolidation

## Scope of this increment

This PR introduces a shared browser business-rules module for the modern Web POS and routes existing Web POS billing display and restaurant role/workspace mapping through it. It is deliberately additive: the legacy BalajiProduct pages and their public URLs remain in place while parity is brought across incrementally.

## Shared rules

- Currency display accepts integer paise and uses one INR formatter.
- Role aliases are normalized before workspace checks.
- Workspace access is represented centrally for owner, manager, cashier, server/waiter and kitchen roles. Hotel and delivery legacy routes remain preserved, but are not granted by the modern Web POS entitlement map until their server-side workspace contracts are verified.
- Order status vocabulary and allowed lifecycle transitions are explicit and covered by unit tests. This client-side policy is descriptive/validation support; server-side authorization and database lifecycle enforcement remain authoritative.

## Existing module map

| Workspace | Legacy public entry point | Modern Web POS implementation |
| --- | --- | --- |
| Master | `BalajiProduct/master-pos.html` | `web/pos/js/master-workspace.js` |
| Billing | `BalajiProduct/billing-pos.html` | `web/pos/js/billing-workspace.js` |
| Waiter | `BalajiProduct/waiter-pos.html` | `web/pos/js/waiter-workspace.js` |
| Kitchen | `BalajiProduct/kitchen-pos.html` | `web/pos/js/kitchen-workspace.js` |
| Hotel | Existing `BalajiProduct/hotel-*.html` routes | Existing hospitality modules under `web/pos/js/hospitality-*` |
| Delivery | `BalajiProduct/delivery-management.html` | Existing delivery workspace and integration modules under `BalajiProduct` |

## Compatibility

No existing public URL is renamed or removed. The Pages publisher continues packaging the complete `BalajiProduct` directory. Existing authentication, terminal enrollment, RLS and server-side entitlement checks remain in force.

## Remaining parity work

The legacy and modern workspace UIs still have separate view implementations. Full feature parity requires workspace-by-workspace browser tests against both entry points and a follow-up extraction of their data adapters. This PR does not claim those UIs have already been fully unified.
