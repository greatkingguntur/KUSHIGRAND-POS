import unittest
import production_readiness as readiness

class ProductionReadinessTests(unittest.TestCase):
    def test_required_workflows_are_present_and_pr_gated(self):
        passed, errors = readiness.check()
        workflow_errors = [e for e in errors if "workflow" in e.lower()]
        self.assertEqual(workflow_errors, [])
        self.assertEqual(len(readiness.REQUIRED_WORKFLOWS), 5)

    def test_five_signed_android_variants_are_declared(self):
        source = (readiness.ROOT / ".github/workflows/android-production-release.yml").read_text()
        for app, app_id in readiness.ANDROID_IDS.items():
            self.assertIn(f"app: {app}", source)
            self.assertIn(app_id, source)
            mode = {"master": "main", "waiter": "server"}.get(app, app)
            self.assertRegex(source, rf"- app: {app}\s+mode: {mode}\s+application_id: {app_id}")
        self.assertEqual(source.count('POS_APP="${{ matrix.mode }}"'), 2)
        self.assertIn("verify --verbose --print-certs", source)
        self.assertIn("jarsigner -verify", source)
        self.assertIn('dirname "$APKSIGNER"', source)
        for step in source.split("      - name: Build signed release ")[1:]:
            build = step.split("      - name: ", 1)[0]
            for key in ["ANDROID_KEYSTORE_PASSWORD", "ANDROID_KEY_ALIAS", "ANDROID_KEY_PASSWORD"]:
                self.assertIn("secrets." + key, build)

    def test_external_acceptance_is_never_claimed_as_ci_verified(self):
        report = readiness.report()
        self.assertIn("does not certify external production configuration", report)
        self.assertIn("Google Play Console", report)
        self.assertIn("physical", report)
        self.assertGreaterEqual(len(readiness.MANUAL_GATES), 8)

    def test_release_report_lists_actual_repository_gaps(self):
        report = readiness.report()
        self.assertIn("Repository evidence checks passed", report)
        self.assertIn("External/manual certification gates outstanding", report)

if __name__ == "__main__":
    unittest.main()
