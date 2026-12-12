# DM-PR6 — Payments, settlement and delivery analytics

All monetary values are stored as integer INR paise. Delivery payments are append-oriented, idempotent records linked to a single delivery order; status distinguishes pending, authorized, captured, failed and cancelled. COD and manually confirmed UPI capture are owner/manager operations through a role-checked RPC. Razorpay and marketplace callbacks must use trusted service-role adapters and preserve provider payment/refund IDs. The database never trusts client-submitted provider webhook status.

Refunds are separately recorded and bounded by the captured payment amount. Refund processing is idempotent. Failed payment attempts remain visible without being counted as revenue.

Marketplace settlement ingestion accepts a normalized statement from an authorized Swiggy/Zomato adapter. Gross sales, commission, delivery fee, restaurant discount, promotional cost, tax withheld, refund, signed adjustment and net payout remain separate. Each line is matched by provider order ID to the marketplace order link; expected net payout is calculated from those normalized components and differences are marked for review. The database does not guess provider accounting semantics: adapter normalization must follow the partner's approved statement/API contract.

The `delivery_financial_analytics` view exposes order-level payment, refund, payout, rider-cost and elapsed-time facts under invoker RLS. Average preparation/delivery time and late-delivery rate should be computed from completed orders only; orders with missing timestamps are excluded. Repeat-customer reporting must use tenant-scoped normalized customer identifiers and avoid exposing phone numbers in aggregate reports.

Live Razorpay capture/refunds require configured Razorpay credentials, webhook signature verification, and the existing payment provider account. Swiggy/Zomato statement imports require partner-authorized credentials and provider statement formats. Until configured, the ledger, manual COD/UPI recording, normalized import RPC and variance reporting are available without falsely marking external transfers as settled.
