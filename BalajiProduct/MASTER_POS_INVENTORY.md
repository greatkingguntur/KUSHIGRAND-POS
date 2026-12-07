# Master POS inventory, ingredients and recipes

This feature adds tenant-scoped inventory tracking to the existing browser Master POS.

- Menu-item stock tracking and low-stock thresholds.
- Ingredient catalogue with g/ml/each units and opening balances.
- Idempotent ingredient restock/adjustment RPC with insufficient-stock protection.
- Recipe component quantities linked to menu items.
- RLS restricts reads to restaurant members and writes to owners/managers.
- Does not auto-decrement stock on order completion; that requires an atomic order lifecycle integration and is intentionally a separate feature tranche.
- Does not create restaurants or alter the free-access/authentication model.
