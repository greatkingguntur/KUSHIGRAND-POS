# Marketplace store availability

The online_store_availability table stores desired and last partner-confirmed availability for each verified outlet. Owner/manager requests are serialized per restaurant/outlet, revisioned, and written to the shared outbox with an idempotency key.

The trusted worker may dispatch update_store_availability only when the selected approved partner/outlet capability and exact API contract support it. A successful worker completion updates the confirmed value; a dead-letter result marks the sync state as an error. Revision checks prevent a late worker result from overwriting a newer request.

Pending or unverified outlets cannot queue store availability commands. The browser never calls Swiggy, Zomato or an aggregator directly and never receives partner credentials. The database RPC does not assume that either channel supports a particular availability operation; capability checks remain mandatory in the partner adapter.
