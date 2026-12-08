# Marketplace settlement reconciliation

Settlement statements are stored as normalized batches and lines, with every record
scoped to the restaurant and channel connection. The trusted adapter must normalize
all monetary amounts to INR paise and preserve the provider's own settlement
reference. The database does not calculate a provider's payout formula.

Each line records reported order amount, commission, tax withheld, restaurant
discount, signed other adjustment and net payout as separate values. The reported
net payout is stored as supplied by the normalized adapter; it is not inferred from
gross order totals.

Order matching uses the restaurant, channel and external order ID. A gross amount
comparison is performed only when the adapter explicitly sets
`order_amount_comparable=true`, after verifying that the partner's amount has the
same accounting basis as Funtastik's canonical order total. Otherwise the line is
marked `not_comparable` and sent for review rather than presenting a false match.
Unmatched orders and variances are visible to restaurant owners/managers.

Batch ingestion is service-role-only and idempotent by restaurant, channel and
external settlement ID. Provider-specific settlement APIs, statement formats,
commission semantics and credentials must come from the approved partner's sandbox
and production documentation.
