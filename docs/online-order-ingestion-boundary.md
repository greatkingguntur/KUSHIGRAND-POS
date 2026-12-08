# Online-order ingestion boundary

The partner-specific webhook adapter must authenticate the request using the exact
headers/signature rules in the selected partner's approved documentation. It must
resolve the configured outlet to one active Funtastik connection, validate the
provider payload, normalize monetary amounts to integer INR paise, mask customer
phone numbers, and only then call `public.ingest_online_order`.

The RPC is deliberately service-role-only. It checks that the connection belongs to
the supplied restaurant and channel, inserts the order once using the restaurant /
channel / external-order unique key, inserts line items only for a newly created
order, and records the external event under its idempotency key. Duplicate order
deliveries do not overwrite the first accepted order or duplicate its line items.
Partner retries, event ordering, status transition rules, signature verification,
and provider-specific error responses remain responsibilities of the adapter and
must be implemented against the partner's approved sandbox contract.

Never expose the Supabase service-role key to the browser. Do not activate a
connection until partner credentials, webhook verification and outlet ownership
have been verified server-side.
