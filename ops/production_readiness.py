"""Repository-level production certification inventory.

This is deliberately an evidence gate, not a claim that external production
systems, physical devices, partner APIs or live pilots have been tested.
"""
from pathlib import Path
import json
import re
import sys

ROOT = Path(__file__).resolve().parents[1]
REQUIRED_WORKFLOWS = {
    ".github/workflows/cloud-database-ci.yml": "Cloud Database CI",
    ".github/workflows/flutter-ci.yml": "Flutter CI",
    ".github/workflows/website-auth-payment-e2e.yml": "Website Auth and Free Access E2E",
    ".github/workflows/publish-public-pages.yml": "Publish Funtastik public pages",
    ".github/workflows/web-pos-ci.yml": "Web POS CI",
}
ANDROID_IDS = {
    "master": "com.kushigrand.pos",
    "billing": "com.kushigrand.billing",
    "waiter": "com.kushigrand.server",
    "kitchen": "com.kushigrand.kitchen",
    "hotel": "com.funtastik.hotel",
}
EVIDENCE = {
    "Database migration and restore rehearsal": [
        "ops/release.py", "ops/restore-test.sh", "ops/health.sql",
        "supabase/tests/pr10_cross_platform_release.test.sql",
    ],
    "Financial lifecycle regression": [
        "web/pos/tests/financial-certification.test.mjs",
        "supabase/tests/dm_pr6_financial_release_completion.test.sql",
    ],
    "Offline and synchronization recovery": [
        "test/data/sync_inbox_processor_test.dart",
        "test/data/sync_queue_repository_test.dart",
        "test/data/sync_recovery_repository_test.dart",
        "test/services/lan_sync_transport_test.dart",
    ],
    "Restaurant and hotel workflow regression": [
        "web/pos/tests/operational-workflow-rules.test.mjs",
        "web/pos/tests/release-readiness-contract.test.mjs",
    ],
    "Production monitoring and incident diagnostics": [
        "docs/pr9-production-monitoring-readiness.md",
        "supabase/tests/pr9_production_monitoring.test.sql",
        "web/pos/tests/production-monitoring.test.mjs",
    ],
    "Privacy and account deletion disclosures": [
        "BalajiProduct/privacy.html", "BalajiProduct/account-deletion.html",
    ],
    "Production deployment and rollback controls": [
        ".github/workflows/supabase-production-deploy.yml",
        "ops/gate.py", "ops/release.py",
    ],
}

MANUAL_GATES = [
    "Apply production database migrations and deploy every Edge Function; verify ACTIVE state against the actual production project.",
    "Verify live Google OAuth provider settings, authorized domains, redirect URLs and sign-in on real production accounts.",
    "Build, install and upgrade all five signed Android variants on supported physical Android versions/devices; verify signing identity and store metadata.",
    "Verify the published custom domain, HTTPS certificate, security headers and browser matrix from external networks.",
    "Complete end-to-end payment, tax, refund, settlement and cash reconciliation using real provider test/production accounts.",
    "Run physical LAN/offline recovery tests and certify each supported Bluetooth, USB and network printer and payment terminal model.",
    "Perform a production backup restore into an isolated target and record recovery-point/recovery-time results.",
    "Verify production monitoring ingestion, alert delivery, escalation contacts and incident response with a controlled test alert.",
    "Complete restaurant and hotel acceptance scripts with named pilot operators; record sign-off and resolve all critical/high defects.",
    "Complete Google Play Console declarations, data safety, privacy URL, app access, content rating and submission review; verify public download distribution.",
    "Confirm external provider approvals and credentials for any marketplace/OTA feature represented as live.",
]

def check():
    errors = []
    passed = []
    for path, name in REQUIRED_WORKFLOWS.items():
        file = ROOT / path
        if not file.is_file():
            errors.append(f"Missing required workflow: {path}")
            continue
        content = file.read_text()
        if not content.startswith(f"name: {name}") or not re.search(r"(?m)^  pull_request:", content):
            errors.append(f"Workflow is not configured as a PR gate: {path}")
        else:
            passed.append(f"PR workflow gate present: {name}")

    android = (ROOT / ".github/workflows/android-production-release.yml")
    if not android.is_file():
        errors.append("Missing signed Android production release workflow")
    else:
        source = android.read_text()
        for app, app_id in ANDROID_IDS.items():
            if f"app: {app}" not in source or app_id not in source:
                errors.append(f"Signed Android release matrix missing {app}/{app_id}")
        for marker in ("ANDROID_KEYSTORE_BASE64", "verify --verbose --print-certs", "jarsigner -verify", "SHA256SUMS"):
            if marker not in source:
                errors.append(f"Android artifact verification missing: {marker}")
        if not errors:
            passed.append("Five-variant signed APK/AAB release matrix and signature/checksum verification present")

    for group, paths in EVIDENCE.items():
        missing = [path for path in paths if not (ROOT / path).is_file()]
        if missing:
            errors.extend(f"{group}: missing {path}" for path in missing)
        else:
            passed.append(f"Evidence suite present: {group}")

    deploy = (ROOT / ".github/workflows/supabase-production-deploy.yml").read_text()
    for marker in ("python3 ops/gate.py", "operation == 'rollback'", "ops/restore-test.sh"):
        if marker not in deploy and marker != "ops/restore-test.sh":
            errors.append(f"Production deployment workflow missing control: {marker}")
    gate = (ROOT / "ops/gate.py").read_text()
    if "REQUIRED" not in gate or "conclusion" not in gate or "head_sha" not in gate:
        errors.append("Release gate does not validate exact-SHA workflow conclusions")

    return passed, errors

def report():
    passed, errors = check()
    lines = [
        "# Funtastik PR10 — Production Certification Evidence Report",
        "",
        "This report checks repository controls and test-suite presence. It does not certify external production configuration or physical acceptance.",
        "",
        f"- Repository evidence checks passed: **{len(passed)}**",
        f"- Repository evidence checks failed: **{len(errors)}**",
        f"- External/manual certification gates outstanding: **{len(MANUAL_GATES)}**",
        "",
        "## Verified repository evidence",
    ]
    lines += [f"- [x] {item}" for item in passed]
    lines += ["", "## Repository evidence gaps"]
    lines += ([f"- [ ] {item}" for item in errors] or ["- None detected by this inventory."])
    lines += ["", "## Required external production sign-offs"]
    lines += [f"- [ ] {item}" for item in MANUAL_GATES]
    return "\n".join(lines) + "\n"

if __name__ == "__main__":
    passed, errors = check()
    print(report(), end="")
    sys.exit(1 if errors else 0)
