# Marketplace menu availability sync

Restaurant owners and managers can set desired availability for an active mapped
marketplace item/variant. The request is stored as desired state and emitted to the
shared online-order outbox with a monotonically increasing mapping revision.

The last confirmed marketplace availability is kept separately from the desired
state. It changes only when the trusted partner worker reports successful delivery.
A dead-letter result marks the mapping's availability sync as an error; retrying
jobs remain pending. Revision checks prevent an older worker result from overwriting
a newer restaurant decision.

This is a provider-neutral command contract. The partner adapter must verify that
the configured partner and channel support item availability updates before
sending. No menu API endpoint, payload schema, credential, or stock semantics are
assumed here. A connection must be active and the item mapping must be active before
a request can be queued.
