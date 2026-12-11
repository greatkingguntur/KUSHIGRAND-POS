# PR3 — Device enrollment and authentication hardening

## Scope in this slice

- Represent active restaurant memberships as explicit workspace choices.
- Normalize legacy `waiter` role to `server`.
- Never silently select the first tenant when multiple eligible restaurants are returned.
- Honor an explicit restaurant selection and the required POS app role.
- Keep device credential issuance, rotation and revocation behind the trusted
  `manage-device-credential` Edge Function; clients never receive the service-role key.
- Keep the existing one-time raw token response contract and hash-only database storage.

## Security boundaries

- Membership eligibility is still sourced from the authenticated
  `restaurant-dashboard` response; this selector is a client-side UX guard, not
  an authorization boundary.
- Database RLS, trusted Edge Functions, device credential verification and
  canonical ingestion remain authoritative.
- An unknown or mismatched restaurant selection fails closed.
- Multiple eligible workspaces require an explicit selection; ordering from the
  API is never treated as user intent.

## Follow-up

The app entry flow must present the eligible workspace list and pass the
selected `restaurant_id` into session resolution. This PR adds the tested
selection contract; the UI integration is tracked as the next PR3 slice.

<!-- Main-branch CI refresh: auth, public pages, and Web POS verification. -->
