# PR7 — Multi-Outlet Management

Adds an owner-scoped restaurant group layer over existing Funtastik restaurant accounts.

## Delivered foundation
- Create a restaurant group and attach existing restaurants as outlets after verifying the caller is an owner of each restaurant.
- Unique outlet codes and display names within a group.
- Group-level central menu catalogue mappings and outlet-level price/availability overrides.
- Central supplier directory with outlet assignment mapping.
- Central promotion records with optional outlet targeting.
- Outlet sales and expense reporting views sourced from existing restaurant orders and accounting expenses.
- Group audit timeline for group creation, outlet attachment and menu override changes.
- RLS and security-definer RPCs enforce the authenticated group owner boundary. Direct table writes are revoked.

## Important operational boundaries
- An outlet is an existing Funtastik restaurant account linked to a group; this does not silently merge restaurant data or memberships.
- Staff and roles remain managed by each outlet's existing restaurant membership system. This PR establishes the outlet boundary but does not automatically provision staff into other restaurants.
- The central menu table is a catalogue mapping; it does not clone menu items or rewrite order references. Outlet overrides are stored centrally and require POS menu-read integration before checkout prices are changed.
- Inventory remains outlet-scoped in the existing inventory ledger and locations. Cross-outlet transfers must use the existing inventory transfer workflow per outlet; this PR does not fabricate a cross-tenant stock movement.
- Consolidated sales/expense views are operational summaries, not statutory consolidated financial statements. Supplier and promotion registries are central records; purchase and discount application flows remain outlet-specific until explicitly integrated.
- The caller must already be an owner in each outlet restaurant. No staff or financial access is granted merely by linking an outlet.
