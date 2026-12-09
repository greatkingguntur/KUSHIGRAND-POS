# PR5C — Restaurant POS orders on guest folios

## Included
- Adds a tenant-scoped, role-checked RPC to transfer an explicitly selected restaurant POS order to an active in-house guest stay.
- Uses the source order's final total and retains the source order, room and stay references.
- Creates a single food-and-beverage folio charge and updates the folio balance in the same database transaction.
- Prevents duplicate posting and cross-stay reassignment; room-service orders are excluded because they are already posted by the room-service workflow.
- Adds an authenticated Supabase Edge Function and a Master POS room-service workspace control for transferring an existing POS order by ID to the selected guest stay.

## Deliberately excluded
- GST and invoice presentation (PR5D).
- Settlement, split tender and discounts (PR5E).
- Refunds/reversals (PR5F).
- No subscription, payment gateway or paid-access functionality.

## Validation
- pgTAP checks the RPC, grants, source-order references, uniqueness and existing RLS.
- Cloud Database CI and Flutter/Web CI must pass before merge.
