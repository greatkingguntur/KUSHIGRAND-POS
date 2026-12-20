# Restaurant access and session operations

Deploy migration 202612310223 before updating restaurant-dashboard and the other Edge Functions via the PR1 workflow. Refresh the PostgREST schema cache and verify my_pos_sessions as a verified test user. Confirm Realtime publishes pos_access_signals. Pages publishes independently. It tolerates a missing session-list RPC during rollout and still checks authenticated user and active membership.

## Access

Use Google for owners or a verified staff login. Owner and manager can use Master. Cashier uses Billing, server (including legacy waiter) uses Waiter, and kitchen uses Kitchen. Staff administration assigns roles from Staff invitations. An active owner can change another active non-owner's role. A change clears custom grants and revokes credentials registered by that member at this outlet. Re-enroll affected terminals. Billing-specific permissions remain governed by the existing billing permission matrix. An account-only view does not grant access to restaurant data.

Browser selection is scoped to user and tab, with a validated last-used preference. Switch reloads the workspace. Finish unsent work first. Billing drafts are tab-local for up to eight hours and scoped by restaurant and user. Old unscoped drafts are discarded on first load. Never share a browser profile across staff without signing out. Use Active sessions or Sign out all devices on the workspace bar. Supabase global logout ends refresh sessions. Already-issued JWTs can remain valid until expiry. Membership checks are authoritative on each protected request.

Android keeps the original SQLite file for the enrolled outlet, or the first selection on an installation without a stored binding. Verify that selection against legacy local data before upgrade. Other outlets use separate database files and backup folders, including their pending queues. Disconnect paired LAN terminals before switching. Finish unsaved orders and sync before switching. Master devices re-enroll after a switch. Only restore backups from the same outlet.

## Revocation and records

Suspension or membership removal invalidates registered device credentials in the same database transaction. Realtime signals prompt a membership check. Clients also refresh at 30-second intervals and on resume. Android cloud sessions lock after 15 minutes without a successful membership check. No offline cloud login is granted. Local PIN login on the Master checks active staff separately, with five failures locking a user for five minutes across restarts. PIN successes, failures and lockouts for known users are recorded locally without PINs. Local access is independent of cloud sessions.

Use Supabase Auth audit logs for sign-ins, token activity and logout. The RLS-protected pos_access_signals records membership and device lifecycle events without tokens. Use the existing administrative audit for permanent staff deletion. Removing a membership retains the account. Permanent deletion requires explicit owner confirmation and rejects self, owner, multiple-restaurant and business-history cases. A failed Auth deletion after membership removal requires administrator review.

## Verification

Run Cloud Database CI including deletion policy tests and transactional SQL fixtures, Flutter CI, both Playwright suites and the Web POS Node tests. In staging, exercise two outlets and two devices, revoke an active staff member, confirm global logout and re-enrollment, and verify offline expiry after airplane mode. Use disposable identities only for hosted deletion acceptance.
