# Verified marketplace channel capabilities

A channel connection is not considered operational merely because a restaurant entered an outlet ID. The capability registry is written only by the trusted service-role partner adapter after the partner's sandbox checks and certification evidence have been completed.

The registration RPC accepts an explicit boolean capability object and rejects unknown keys or non-boolean values. The verified capabilities describe whether the approved connection can receive orders, accept orders, update order status, update item availability, update store availability, provide settlement reports and provide rider updates. Missing capabilities default to false. `receives_orders` must be explicitly supplied; the outlet becomes active only when that capability is verified true, otherwise it is paused.

The verification reference is an audit label only, not a credential or secret. Do not store API keys, tokens, webhook signatures, raw authorization headers or customer data in this table. Credentials remain in server-side secret storage.

Every outbound worker action must check the capability row for the exact restaurant and connection before dispatch. A capability marked false or absent must be treated as unsupported. A UI control or queued outbox command does not itself certify provider support.

This registry does not select UrbanPiper or any other partner, and it does not implement partner authentication, webhook signatures, endpoints or payload mappings. Those require the chosen partner's approved current documentation and credentials.