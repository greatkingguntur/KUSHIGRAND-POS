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
