# Hotel Channel Manager — HCM-PR1 operations

The HCM-PR1 foundation supports Booking.com, Expedia and Agoda connection records,
hotel property identifiers, room-type mappings, activity logs and a mock adapter.
Mock test success is explicitly labelled as a mock result; it is not a live OTA
connection. Production provider handshakes are delivered in the later provider
integration phase and require formal partner authorization.

## Credential encryption

Provider credentials are accepted only by the `hotel-channel-manager` Supabase
Edge Function. The browser never reads or writes `integration_credentials`.
The function encrypts credential JSON using AES-256-GCM before storing ciphertext,
nonce and key version. The encryption key is never stored in the database.

Generate a 32-byte key and configure it as a Supabase Edge Function secret:

```sh
openssl rand -base64 32
supabase secrets set INTEGRATION_CREDENTIALS_ENCRYPTION_KEY='<generated-base64-value>'
```

Add the generated value as the GitHub repository Actions secret named
`INTEGRATION_CREDENTIALS_ENCRYPTION_KEY`. The Supabase Production Deployment
workflow transfers that secret to Supabase before deploying the function. Do not
commit the generated key or paste it into browser configuration. If the secret
is absent or malformed, credential writes fail closed. Connection setup without
credentials and mock adapter testing remain available.

## Connection modes

- `mock`: local contract test; may show Connected only after the mock handshake
  succeeds. Activity records state that no OTA connection was made.
- `sandbox`: remains Pending until the authorized provider sandbox adapter is
  implemented and configured.
- `live`: remains Pending until provider authorization and live adapter support
  are completed. It must not be represented as Connected by a mock result.

## Access model

Authenticated hotel members can read connection and room-mapping metadata.
Only active hotel owners/managers can use the Edge Function to manage connections.
Credential rows have no authenticated RLS policy and are accessible only through
the service-role Edge Function. Every Edge Function request checks the signed-in
user's hotel-admin access against the restaurant's hotel property.
