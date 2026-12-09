# PR5B — Tariffs, extra charges and reservation deposits

## Included
- Snapshot each room's configured tariff and tariff basis on stay creation; existing stays receive a safe backfill from their assigned room.
- Post room tariff to the guest folio using the immutable stay snapshot and calculated nights/days/hours.
- Add idempotent, server-validated additional folio charges for laundry, food & beverage and miscellaneous services.
- Record reservation deposits as an append-only received/applied ledger with cash, UPI, card and bank-transfer tender types.
- Apply an unapplied reservation deposit to the matching guest stay folio as a normal folio payment, atomically updating the paid balance.
- Enforce restaurant tenant boundaries, manager authorization for deposit application and room-tariff posting, and owner/manager/server authorization for collections and extra charges.

## Deliberately excluded
- Refund/reversal entries are reserved for PR5F.
- GST computation and invoice rendering are reserved for PR5D.
- No Razorpay, subscription billing, pricing or paid-access controls are introduced.

## Verification
pgTAP assertions cover the new schema, RPC signatures, RLS and grants. Cloud Database CI and Flutter/Web CI must pass before merge.
