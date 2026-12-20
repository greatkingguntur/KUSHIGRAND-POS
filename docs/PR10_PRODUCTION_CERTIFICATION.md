# PR10 — Final Production Certification, Deployment and Public Launch

## Purpose
PR10 establishes the final repository release gate and produces an auditable evidence inventory. The gate distinguishes automated repository evidence from external production sign-offs. A passing CI run is not represented as proof of live OAuth, partner approval, physical hardware compatibility, Play Store acceptance, or a restaurant pilot.

## Automated repository controls
- The five required pull-request workflows remain mandatory validation surfaces: Cloud Database CI, Flutter CI, Website Auth and Free Access E2E, Publish Funtastik public pages, and Web POS CI.
- Cloud Database CI runs migration-manifest/checksum validation, Python release tests, Deno tests, a clean local Supabase migration/test run, and an isolated restore rehearsal.
- Flutter CI runs `flutter analyze` and the full Flutter test suite.
- Web POS CI runs browser module syntax checks, public-site validation, Node regression tests, and Playwright browser authentication/workspace tests.
- The signed Android production workflow defines Master, Billing, Waiter, Kitchen and Hotel variants; requires private signing secrets; verifies APK/AAB signatures, package IDs and SHA-256 checksums.
- The Supabase deployment workflow gates release/rollback against successful exact-SHA main workflows, validates migration history, checks recent backups, deploys functions and verifies ACTIVE status.
- The repository inventory checks for database/restore, financial, offline-sync, restaurant/hotel, monitoring, privacy/account-deletion and deployment evidence suites.

## Evidence report
Run from the repository root:

```bash
python3 ops/production_readiness.py
python3 -B -m unittest discover -s ops
```

The report lists repository evidence checks, gaps, and external/manual certification tasks. The script exits non-zero if required repository evidence is missing.

## External production certification — not provable by GitHub CI alone
The following require authorized production accounts, actual devices, provider consoles, project credentials or signed operator evidence:
1. Production Supabase migrations and Edge Function deployment; confirm every function is ACTIVE.
2. Google OAuth provider configuration, authorized domains and redirect URLs verified with live accounts.
3. Signed install/upgrade tests for all five variants on physical Android devices and supported OS versions.
4. Public domain, TLS, security headers and browser compatibility checked from external networks.
5. Full payment, GST/tax, refunds, settlements and cash reconciliation using provider test accounts.
6. Offline/LAN recovery and printer/terminal certification across declared supported hardware models.
7. Isolated backup restore with recorded recovery-point and recovery-time results.
8. Controlled monitoring alert delivery and incident escalation drill.
9. Restaurant and hotel acceptance testing, named pilot sign-off and critical/high defect closure.
10. Google Play Console data safety, privacy, app access, content rating and review/submission completion.
11. Official Swiggy/Zomato/OTA partner approvals and credentials before those integrations can be called live.

## Release decision
A successful PR and five green checks establish that the code passes the configured automated gates at that commit. Public production launch remains **conditional** until the external sign-offs above are recorded. Do not describe the product as fully production-certified or Google Play approved based on CI alone.

## Rollback and emergency recovery
Use the existing Supabase production deployment workflow's rollback operation only for a previously verified ancestor commit and only when migration/configuration compatibility checks pass. Database migrations are not automatically reversed by restoring Edge Function source. For database incidents, restore to an isolated target first, validate integrity and tenant isolation, and follow the approved backup recovery procedure before redirecting production traffic. Preserve incident logs and record the deployed commit, migration version, function versions and operator approval.
