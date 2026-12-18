# PR5 — Customer CRM & Loyalty

## Delivered
- Central restaurant-scoped customer profiles with phone/email, birthday and anniversary, preferences, dietary notes and staff notes.
- Purchase history and captured-payment context through `billing_customer_purchase_history_v`.
- Customer lifetime value and visit/order aggregates through `billing_customer_clv_v`.
- Wallet transaction ledger using the existing wallet RPC and append-only transaction history.
- Loyalty ledger, controlled point redemption, manual adjustment and automatic earning on completed customer-linked orders.
- One point per ₹100 of completed order value by default; active assigned tier multipliers apply. Earnings are idempotent per order.
- Manager-created reward tiers with lifetime-spend eligibility checks and manager-controlled tier assignment.
- Manager-created coupons with date windows, minimum order, maximum discount, usage limits and per-customer limits; redemption is atomic and order-idempotent.
- Birthday, anniversary, win-back, loyalty and custom campaign drafts with consent-filtered audience records.
- Customer feedback and 1–5 star ratings.
- Marketing/profiling/data-processing consent history and manager-audited cashier-access restrictions.
- CRM access is tenant-scoped with role-based RLS; restricted customer profiles are hidden from cashiers and remain available to owners/managers.

## Important operating boundaries
- Campaigns are drafted/scheduled and eligible recipients are recorded. Actual SMS, WhatsApp or email delivery requires a separately configured, approved messaging provider; this PR does not claim that messages have been sent.
- Birthday and anniversary audiences are computed from the stored month/day and campaign execution time. A scheduler/provider is needed for unattended execution.
- Loyalty earning runs when a customer-linked order transitions to `completed`; it does not retroactively award points for older completed orders.
- Coupon redemption records a validated discount against an order. The calling checkout flow must apply the returned paise discount to the bill before final payment.
- Lifetime value is based on completed customer-linked order totals captured by the order lifecycle; it is an operational CRM metric, not audited accounting revenue.
- Customer preferences are optional and should only be collected with an appropriate lawful basis and clear notice.

## Validation
The migration includes pgTAP coverage for schema, security-invoker views, RLS, grants, CRM RPCs and automatic loyalty trigger presence. Required repository CI gates remain authoritative before merge.
