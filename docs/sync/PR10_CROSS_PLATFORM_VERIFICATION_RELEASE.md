# PR10 — Cross-Platform Verification & Release

## Objective

Provide a final, repeatable release gate for the existing Funtastik POS implementation across Android and Web. This PR adds verification coverage; it does not replace the sync engine, payroll engine, tenant model, role catalogue or production deployment configuration.

## Release acceptance coverage

| Requirement | Automated evidence |
|---|---|
| Android → Web synchronization | Android durable outbox tests, trusted cloud ingestion tests, web realtime subscription tests |
| Web → Android synchronization | Cloud change-feed/cursor recovery tests and Android inbox processor tests |
| Payroll calculation accuracy | Existing payroll calculation engine test suite and calculation migration invariants |
| Tenant isolation and RLS | Existing tenant-isolation suites plus PR10 database assertions for payroll and sync tables |
| Role and permission testing | Existing Web permission/auth tests, Android membership/device enrollment tests and Hospitality role matrix |
| Payroll duplicate prevention | Unique tenant/period payroll-run constraint; unique employee/run calculation-item constraint; idempotent run creation |
| Production deployment and release verification | All five required PR workflows, including public-page publishing; verify the resulting main deployment and artifact separately |

## Duplicate-prevention guarantees

- A restaurant has at most one payroll calculation run for a given period.
- A payroll run has at most one calculation item per employee.
- Recalculation reuses the existing run and replaces its draft calculation items rather than creating a second run.
- Cloud sync receipts are unique by restaurant, device and idempotency key. Replaying an identical operation is treated as a duplicate; reusing the key for a different payload is rejected.
- Payroll items reference their run and employee using tenant-scoped foreign keys.

## Required pull-request checks

All five checks must pass on the final PR10 head SHA:

1. Cloud Database CI
2. Flutter CI
3. Website Auth and Free Access E2E
4. Publish Funtastik public pages
5. Web POS CI

The PR10 Web POS regression suite also verifies that the repository continues to include executable Android↔Web sync, payroll, tenant, role and deployment gates.

## Production release verification

A successful CI run proves the tested code and deployment workflow completed; it does not, by itself, prove real Android devices exchanged live production data. After merge, verify:

- Public pages publish successfully and the production site responds.
- Web POS authentication and free-access E2E complete against the intended deployment.
- An Android-originated test order is visible in Web POS after sync.
- A Web-originated test order is visible on the paired Android terminal after sync.
- Retrying a delivered event does not duplicate the order or its financial effects.
- Two separate test restaurants cannot read or mutate one another's records.
- Owner/manager, cashier, waiter and kitchen permissions match their assigned capabilities.
- Re-running payroll calculation for the same restaurant and period does not create a second run or duplicate employee items; totals reconcile to the existing calculation test fixtures.
- Android artifact workflow, if run, identifies the exact merged main SHA. Debug APKs are test artifacts, not signed Play Store releases.

Use test tenants and synthetic orders only. Never place credentials, pairing tokens, PINs, customer details or payment data in the release report.

## Evidence record

| Gate | Result | Run / reference |
|---|---|---|
| PR10 head SHA | Pending | |
| Cloud Database CI | Pending | |
| Flutter CI | Pending | |
| Website Auth and Free Access E2E | Pending | |
| Publish Funtastik public pages | Pending | |
| Web POS CI | Pending | |
| Public production site | Pending post-merge verification | |
| Android → Web live sync | Pending real-device verification | |
| Web → Android live sync | Pending real-device verification | |
| Cross-tenant production-like test | Pending | |
| Payroll recalculation / duplicate prevention | Covered by SQL constraints and CI; production-like replay pending | |

## Release decision

Merge is permitted only when all five required workflows pass on the exact PR10 head and GitHub reports the pull request mergeable. Mark live synchronization and production acceptance complete only after observing the actual deployed system with paired Android devices and isolated test tenants.
