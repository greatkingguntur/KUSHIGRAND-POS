import datetime as dt
import unittest
from unittest.mock import patch
import release as r


class ReleaseTests(unittest.TestCase):
    def test_inventory(self):
        self.assertEqual(r.manifest()[r.PAYMENT], "handler")
        self.assertGreaterEqual(len(r.migrations()), 225)

    def test_duplicate(self):
        with self.assertRaises(ValueError):
            r.unique([("sync", "handler"), ("sync", "gateway")])

    def test_missing(self):
        with patch.object(r.Path, "glob", return_value=[]):
            with self.assertRaises(ValueError):
                r.manifest()
            with self.assertRaises(ValueError):
                r.migrations()

    def test_binding(self):
        prod = r.client()[0].split("/")[2].split(".")[0]
        r.target("production", prod)
        for env, ref in [("development", prod), ("staging", prod), ("production", "x"*20)]:
            with self.assertRaises(ValueError):
                r.target(env, ref)

    def test_backup(self):
        for hours, status, ok in [(1,"COMPLETED",True),(40,"COMPLETED",False),(1,"FAILED",False)]:
            when = dt.datetime.now(dt.timezone.utc) - dt.timedelta(hours=hours)
            self.assertEqual(r.backup_available({"backups":[
                {"status":status, "inserted_at":when.isoformat()}]}), ok)

    def test_workflow_gate(self):
        import gate
        runs = [dict(path=name, head_sha="current", head_branch="main", event="push",
                     id=1, conclusion="success") for name in gate.REQUIRED]
        self.assertFalse(gate.blocked(runs, "current"))
        self.assertTrue(gate.blocked(runs, "other"))
        runs.append(dict(runs[0], id=2, conclusion=None))
        self.assertEqual(gate.blocked(runs, "current"), [runs[0]["path"]])

    def test_flutter_and_browser_config(self):
        import subprocess
        import sys
        import json
        subprocess.run([sys.executable, "ops/release.py", "client"], check=True)
        config = json.loads(r.Path("build/pos-client.json").read_text())
        url, key = r.client()
        self.assertEqual(config, {"SUPABASE_URL":url, "SUPABASE_ANON_KEY":key,
                                  "SUPABASE_PUBLISHABLE_KEY":key})

    def test_release_and_rollback(self):
        from unittest.mock import Mock
        versions = r.migrations()
        env = dict(TARGET="staging", CONFIGURED_TARGET="staging",
                   GITHUB_REF="refs/heads/main", GITHUB_SHA="test",
                   SUPABASE_PROJECT_REF="a"*20, SUPABASE_ACCESS_TOKEN="example",
                   SUPABASE_DB_PASSWORD="example", DIRECT_PAYMENTS="false")
        def response(ref, path):
            if path == "secrets":
                return [{"name":"INTEGRATION_CREDENTIALS_ENCRYPTION_KEY"}]
            return [{"slug":name,"status":"ACTIVE"} for name in r.manifest()]
        for operation in ("release","rollback"):
            history = ["t", "\n".join(versions)] * 2
            invoke = Mock()
            with patch.dict(r.ENV, dict(env, OPERATION=operation), clear=True), \
                    patch.object(r,"api",side_effect=response), patch.object(r,"run",invoke), \
                    patch.object(r,"report"), patch.object(r.subprocess,"run"), \
                    patch.object(r.subprocess,"check_output",side_effect=history):
                r.deploy(r.manifest(), versions)
            calls = [call.args for call in invoke.call_args_list]
            self.assertEqual(any(c[0]=="db" for c in calls), operation=="release")
            self.assertEqual({c[2] for c in calls if c[0]=="functions"},set(r.manifest())-{r.PAYMENT})
