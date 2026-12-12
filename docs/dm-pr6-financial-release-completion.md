# DM-PR6 financial release completion

The original DM-PR6 ledger stores INR values in paise, records payment failures separately from captures, bounds refunds to captured payments, and ingests normalized Swiggy/Zomato settlement batches through a service-role-only function. The release reporting migration adds an outlet-aware per-order report with gross sales, GST, discounts, platform commission, refunds, payment failures, unresolved settlement lines and net payout. It also adds a provider integration health view aggregating inbound webhook and outbound status queues.

Owners and managers can manually review settlement lines with a mandatory audit note. A review never edits source-reported amounts: a line is marked matched only when the imported expected payout is present and variance is zero; otherwise it remains not-comparable and the batch remains under review. Owners and managers can requeue failed marketplace webhook events and failed outbound status updates. Requeueing does not claim delivery; a configured worker must perform the retry and update the final state.

CSV export can be built from `delivery_financial_release_report` and `delivery_integration_health`, filtered by the authenticated tenant and selected date range. Do not expose guest phone/email fields in aggregate exports.

## Provider and production status

Swiggy and Zomato adapters remain partner-contract boundaries. Live settlement imports and live order/status operations require approved partner access, official API and settlement schemas, production credentials, verified webhook contract, sandbox tests and provider pilot acceptance. Razorpay capture/refund records require the verified payment webhook adapter. No external settlement or payment is treated as confirmed solely from a browser redirect or manual file upload.

## Acceptance boundary

The database enforces tenant-scoped references, service-role settlement ingestion, idempotent payment/refund keys, and owner/manager-only manual review/recovery RPCs. Provider sandbox contract tests and end-to-end production acceptance still require real partner-issued sandbox accounts and credentials. Cross-product Master/Billing/Waiter/Kitchen/Hotel/Inventory regression is separate from these database/reporting changes and must be evidenced by CI rather than inferred from migration tests.
