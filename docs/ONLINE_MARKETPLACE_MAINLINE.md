# Online marketplace mainline

This directory contains the Web POS integration foundation for aggregated Swiggy and Zomato orders. It includes restaurant-scoped channel connections, normalized order ingestion, kitchen handoff, status and availability outboxes, settlement reconciliation, event history, outlet disconnect controls and trusted capability enforcement.

All browser queries remain tenant-scoped and subject to Supabase RLS. Provider credentials belong only in server-side secret storage. Workers must check the verified capability record for the exact active outlet before enqueue/claim/delivery.

The code does not assume that UrbanPiper or another provider has been selected. Live webhook verification and partner API dispatch remain disabled until an approved aggregator is selected and its current authentication, webhook, order, status, menu and certification documentation plus sandbox credentials are available.

No Android/Flutter source is changed by this Web POS integration.

This integration preserves the existing mainline while adding only marketplace changes not already present there; database migration versions are unique and dollar-quoted blocks use matching delimiters.
