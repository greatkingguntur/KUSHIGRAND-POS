# PR9 — Cross-Platform Verification and Release

## Purpose

PR9 is the release gate for the current Funtastik POS mainline. It does not replace the restaurant-local business workflows or weaken tenant boundaries. It consolidates the existing role, Hotel, synchronization, database, browser and Android build checks into an explicit release checklist.

## Automated acceptance coverage

| Area | Required evidence | Existing automated suite / workflow |
|---|---|---|
| Master POS | Menu groups/options and restaurant setup can be managed by an authorized owner | `web/pos/tests/browser-master.spec.mjs`; Web POS CI |
| Billing POS | Checkout records restaurant tenders in paise; no online gateway processing | `web/pos/tests/browser-billing.spec.mjs`; billing calculation and payment policy tests |
| Waiter POS | Table selection, quantity validation and order submission to kitchen | `web/pos/tests/browser-waiter.spec.mjs`; waiter order policy tests |
| Kitchen POS | KOT visibility and item progression through preparing/ready; unauthorized role rejected | `web/pos/tests/browser-kitchen.spec.mjs`; kitchen action policy tests |
| Hotel operations | Reservations, room state, housekeeping, maintenance, inventory, folios, checkout and reporting policies | Hospitality browser and policy suites under `web/pos/tests/`; Hotel SQL tests |
| Web ↔ Android sync | Durable outbox/inbox, retries, idempotency, cursor recovery, TLS-pinned LAN transport and role-aware device enrollment | `test/data/sync_recovery_repository_test.dart`, `test/data/sync_inbox_processor_test.dart`, `test/services/lan_sync_transport_test.dart`, device enrollment tests |
| Tenant isolation | Cross-tenant rows rejected; authenticated membership and device boundaries retained | `supabase/tests/hotel_pr1_tenant_isolation.test.sql`, `trusted_sync_ingestion.test.sql`, `pos_device_credentials.test.sql`, restaurant and hospitality policy tests |
| Production Web | Public website assets/routes, Web POS syntax, browser flows and free-access authentication | Public website validation, Website Auth and Free Access E2E, Web POS CI |
| Android packaging | Four role-specific APK artifacts built from the exact main commit after Flutter CI succeeds | `.github/workflows/android-apk-artifact.yml` |

## Required CI gates

All five workflows must complete successfully for the PR9 head commit:

1. Cloud Database CI
2. Flutter CI
3. Website Auth and Free Access E2E
4. Publish Funtastik public pages
5. Web POS CI

Public website validation is an additional release check. A green result from an older commit does not count; record the run URL and head SHA for the final PR9 commit.

## Android APK release procedure

The repository already contains an Android artifact workflow. It is configured to run after successful Flutter CI on `main` (and can also be dispatched manually). It generates the Android runner, builds the Master, Billing, Waiter and Kitchen APK variants, verifies all four files, and uploads them as one GitHub Actions artifact.

Artifact name format: `funtastik-all-pos-apks-<commit-sha>`.

The current workflow builds debug APKs. They are suitable for controlled installation/testing, not a signed Play Store production release. A signed production release requires protected signing credentials and a separate signing/release process; no signing secrets or keystore are introduced by this PR.

## Manual production acceptance — must be completed on real devices

Automated browser and unit tests cannot prove live Android device behavior. Before calling the release production-accepted, record the following evidence using two separate test restaurants/tenants and at least one Android Master device plus paired Android terminals:

- [ ] Owner/Admin can access Master POS; cashier/staff access is limited by assigned permissions.
- [ ] Billing role can settle a bill and record cash, restaurant UPI or card-terminal tender; unauthorized roles cannot settle.
- [ ] Waiter role can create and submit table orders; order appears once in Kitchen.
- [ ] Kitchen role can update KOT item states; unrelated administration and reports remain inaccessible.
- [ ] Hotel reservation, room allocation, check-in/out, housekeeping, maintenance and folio settlement workflows complete for an authorized hotel member.
- [ ] An order created on Android appears in Web POS after synchronization.
- [ ] An order created in Web POS appears on Android after synchronization.
- [ ] Disconnect/reconnect does not lose or duplicate an order; a retry after interrupted delivery remains idempotent.
- [ ] A user from Tenant A cannot read or mutate Tenant B data in Web or Android.
- [ ] Removing a staff/device membership blocks subsequent access.
- [ ] Public website and production Web POS load successfully on desktop and mobile browsers.

Do not use real customer or payment data for acceptance fixtures. Record tenant IDs in redacted form and never include tokens, PINs, service-role keys, guest personal data or payment credentials in the report.

## Final release report

Complete this section only from actual CI/device evidence. Do not mark a manual test as passed solely because a source-level test exists.

| Evidence | Result | Run / device reference |
|---|---|---|
| PR9 head SHA | Pending | |
| Cloud Database CI | Pending | |
| Flutter CI | Pending | |
| Website Auth and Free Access E2E | Pending | |
| Publish Funtastik public pages | Pending | |
| Web POS CI | Pending | |
| Public website validation | Pending | |
| Android APK artifact (four roles) | Pending | |
| Android ↔ Web acceptance | Pending manual device test | |
| Tenant isolation on production-like tenants | Pending manual + SQL evidence | |
| Hotel end-to-end acceptance | Pending manual + automated evidence | |

### Release decision

Release is eligible for merge only when all required CI gates pass on the final PR9 head and GitHub reports the PR as mergeable. Production acceptance is complete only after the manual device checks above are recorded. The Android artifact must identify the exact verified main commit SHA.
