# PR5D — Hospitality GST invoices and receipts

- Adds restaurant-scoped GST configuration with intra-state (CGST/SGST) or inter-state (IGST) treatment.
- Rates are configured in basis points; the system does not assume a GST slab.
- Issues one immutable invoice per guest folio. A locked per-restaurant counter produces concurrency-safe invoice numbers.
- Stores guest, room, stay, taxable amount, tax components, paid amount and outstanding balance as invoice snapshots.
- Invoice lines snapshot charge descriptions, quantities and paise values; later changes to room/menu configuration do not rewrite issued invoices.
- Adds a browser workspace linked from Hotel Management for GST configuration, open-folio invoice issuance, invoice history and print layout.
- Invoice and folio reads use active tenant-role policies. Invoice creation and GST configuration are server-side, role-checked RPCs.
- Unit tests cover GST split/rounding, disabled GST, invoice numbering and balance validation; pgTAP checks schema, RLS and RPC access.
