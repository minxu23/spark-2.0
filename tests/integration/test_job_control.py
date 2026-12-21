"""Durable stage boundaries, ownership and quota on both remote deployments."""
from pathlib import Path
import secrets
import tempfile
import unittest

from packages.foundation.workspace import Problem, Workspace
from servers.service import Session


class ControlCases:
    def setUp(self):
        root = Path(self.enterContext(tempfile.TemporaryDirectory()))
        self.token = secrets.token_urlsafe(32)
        self.path = root / "jobs.sqlite"
        self.db = Workspace(self.path, self.mode, self.token, enabled=True, quota=1)
        self.owner = Session(self.db, self.token)
        self.account = self.join("member")
        self.job = self.account("submit", request="first", video="abcdefghijk")["id"]

    def join(self, role):
        code = self.owner("invite", role=role)["invitation"]
        return Session(self.db, self.db.call("join", code, {})["token"])

    def state(self, op):
        return self.account(op, id=self.job)["state"]

    def test_queue_restart_and_quota(self):
        self.assertTrue(self.account("capabilities")["jobPause"])
        for _ in range(2):
            self.assertEqual(self.state("pause"), "paused")
        self.assertFalse(self.db.step(self.fail))
        self.db = Workspace(self.path, self.mode, enabled=True, quota=1)
        self.db.recover()
        self.account = Session(self.db, self.account.token)
        self.assertEqual(self.account("jobs")["items"][0]["state"], "paused")
        self.assertEqual(self.state("resume"), "queued")
        with self.assertRaisesRegex(Problem, "not_paused"):
            self.state("resume")
        with self.assertRaisesRegex(Problem, "quota_exhausted"):
            self.account("submit", request="second", video="abcdefghijk")
        self.assertEqual(self.account("capabilities")["remaining"], 0)

    def test_only_finish_the_active_stage(self):
        def collect(payload, cancelled):
            self.assertEqual(self.state("pause"), "pausing")
            self.assertFalse(cancelled())
            return dict(transcript="kept", highlights="highlights", source="youtube")
        class Collector:
            run = staticmethod(collect)
        self.db.step(Collector())
        self.assertEqual(self.state("status"), "paused")
        self.assertFalse(self.db.step(self.fail))
        self.assertEqual(self.account("resume", id=self.job)["stage"], "summarize")
        def summarize(payload):
            self.assertEqual(payload["transcript"], "kept")
            with self.assertRaisesRegex(Problem, "not_pausable"):
                self.state("pause")
            return dict(summary="result")
        self.db.step(summarize)
        self.assertEqual(self.account("status", id=self.job)["summary"], "result")
        self.assertEqual(self.state("status"), "done")

    def test_cancel_during_pause(self):
        def collect(payload):
            self.assertEqual(self.state("pause"), "pausing")
            self.assertEqual(self.state("cancel"), "cancelling")
            return dict(transcript="discard", highlights="highlights", source="youtube")
        self.db.step(collect)
        self.assertEqual(self.state("status"), "cancelled")
        self.assertEqual(self.account("jobs")["items"][0]["stage"], "collect")

    def test_permissions_and_revocation(self):
        guest = self.join("guest")
        self.assertFalse(guest("capabilities")["jobPause"])
        for op in ("pause", "resume"):
            with self.assertRaisesRegex(Problem, "read_only"):
                guest(op, id=self.job)
            with self.assertRaisesRegex(Problem, "unknown_job"):
                self.owner(op, id=self.job)
        self.state("pause")
        self.owner("revoke", id=self.account("capabilities")["member"])
        with self.assertRaisesRegex(Problem, "access_denied"):
            self.state("resume")
        with self.db.transaction() as c:
            state = c.execute("SELECT state FROM jobs WHERE id=?", (self.job,)).fetchone()[0]
        self.assertEqual(state, "cancelled")

    def test_pause_does_not_hide_failure(self):
        def collect(payload):
            self.state("pause")
            return {"error": "no_captions"}
        self.db.step(collect)
        self.assertEqual(self.state("status"), "failed")
        with self.assertRaisesRegex(Problem, "not_paused"):
            self.state("resume")


class TeamControl(ControlCases, unittest.TestCase):
    mode = "team"


class CloudControl(ControlCases, unittest.TestCase):
    mode = "cloud"
