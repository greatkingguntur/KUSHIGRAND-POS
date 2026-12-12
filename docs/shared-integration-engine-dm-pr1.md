# DM-PR1 — Shared Integration Engine

Hotel Channel Manager and Delivery Management share one tenant-aware connection registry, encrypted credential vault, webhook inbox, provider outbox, claim/finish worker RPCs, circuit breakers, activity log and reconciliation ledger. Domain adapters normalize provider payloads while hotel and delivery business records remain separate.

Swiggy and Zomato are registered but live activation is disabled until approved partner access, official API documentation, credentials and successful sandbox certification exist. Funtastik Direct uses the same engine. Mock adapters never claim live provider calls.

Credentials are ciphertext-only in the engine vault; keys and plaintext remain server-side. Inbox/outbox mutations and worker RPCs are service-role-only. Tenant kind/id is carried through composite foreign keys and admin inspection policies. Event versions and provider idempotency keys are persisted. Work is claimed with SKIP LOCKED, retried with bounded exponential backoff, dead-lettered after eight attempts, and circuit-broken after five consecutive outbound failures.
