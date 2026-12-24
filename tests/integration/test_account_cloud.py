import base64
import io
import secrets
import tempfile
import unittest
import zipfile
from pathlib import Path
from unittest.mock import patch

from packages.foundation import account
from packages.foundation.workspace import Problem, Workspace


class Account(unittest.TestCase):
    def setUp(self):
        self.root = Path(self.enterContext(tempfile.TemporaryDirectory()))
        self.owner = secrets.token_urlsafe(32)
        self.space = Workspace(self.root / "db", "cloud", self.owner, enabled=True)
        self.me = self.join(self.space)
        self.key = self.me["token"]
        self.request = dict(primaryToken=self.key, confirm=True)
        self.clock = self.enterContext(patch("time.time", return_value=1000))

    def join(self, space, role="member"):
        invite = space.call("invite", self.owner, dict(role=role))
        return space.call("join", invite["invitation"], {})

    def call(self, op, **data):
        return self.space.call(op, self.key, data)

    def device(self):
        return self.space.call("redeem", self.call("pair")["pairing"], dict(label="test"))["token"]

    def test_roles(self):
        team = Workspace(self.root / "team", "team", self.owner)
        for space, token in [(self.space, self.owner), (self.space, self.device()),
                             (self.space, self.join(self.space, "guest")["token"]),
                             (team, self.join(team)["token"])]:
            self.assertFalse(space.call("capabilities", token, {})["accountSelfService"])
            for op in account.OPERATIONS:
                with self.assertRaises(Problem) as err:
                    space.call(op, token, dict(primaryToken=token, confirm=True) if op.endswith("request") else {})
                self.assertEqual(err.exception.code, 403)

    def seed(self):
        me = self.me["id"]
        with self.space.transaction() as c:
            c.executemany("INSERT INTO docs VALUES(?,?,?,?,1,1)", [
                ("../escape", me, "../../x", "正文"), ("old", me, "old", "hidden"),
                ("shared", "owner", "shared", "hidden")])
            c.execute("INSERT INTO trash VALUES('old')")
            c.executemany("INSERT INTO jobs(id,owner,state,transcript) VALUES(?,?,?,?)", [
                ("../ok", me, "done", "transcript"), ("bad", me, "failed", "hidden"),
                ("other", "owner", "done", "hidden"), ("next", me, "queued", None)])

    def test_recipient_waiting_for_deletion_stays_on_the_list(self):
        doc = self.space.call("put", self.owner, dict(id="a", title="A", body="text", base=0, request="a"))
        self.space.call("share", self.owner, dict(id="a", rev=doc["rev"], scope="member", members=[self.me["id"]], seconds=600))
        self.call("account_delete_request", **self.request)
        self.assertEqual(self.space.call("sharing", self.owner, dict(id="a"))["members"],
                         [dict(id=self.me["id"], expires=1600, suspended=True)])
        self.call("account_delete_cancel")
        self.assertEqual(self.space.call("sharing", self.owner, dict(id="a"))["members"], [dict(id=self.me["id"], expires=1600)])
        self.assertEqual(self.call("read", id="a")["body"], "text")

    def test_export(self):
        self.seed()
        result = self.call("account_export")
        self.assertEqual((result["documents"], result["programs"]), (1, 1))
        with zipfile.ZipFile(io.BytesIO(base64.b64decode(result["zipBase64"], validate=True))) as z:
            self.assertEqual(z.namelist(), ["documents/0001.md", "programs/0001.md"])
            body = "".join(z.read(name).decode() for name in z.namelist())
            self.assertIn("正文", body)
            self.assertIn("transcript", body)
            self.assertNotIn("hidden", body)
        with self.assertRaises(Problem):
            self.call("account_export", owner="owner")
        for field, value in [("MAX_FILES", 1), ("MAX_BYTES", 10), ("MAX_BYTES", 100)]:
            with patch.object(account, field, value), self.assertRaises(Problem) as err:
                self.call("account_export")
            self.assertEqual(err.exception.code, 413)

    def test_lifecycle(self):
        self.seed()
        device = self.device()
        ticket = self.call("pair")["pairing"]
        for data in [{}, dict(confirm=True), dict(primaryToken=self.owner, confirm=True),
                     dict(primaryToken=self.key, confirm=1), dict(self.request, id="owner")]:
            with self.assertRaises(Problem):
                self.call("account_delete_request", **data)
        pending = self.call("account_delete_request", **self.request)
        due = 1000 + 30 * 86400
        self.assertEqual(pending, dict(deletionState="pending", deletionDueAt=due))
        self.space = Workspace(self.root / "db", "cloud")
        self.assertFalse(self.call("capabilities")["subscriptionSources"])
        for op in ["pull", "shelf", "subscription_inbox", "account_export", "jobs", "pair", "rotate"]:
            with self.assertRaises(Problem) as err:
                self.call(op)
            self.assertEqual(err.exception.code, 403)
        for token, op, data in [(device, "pull", {}), (ticket, "redeem", dict(label="x")),
                                (self.owner, "read", dict(id="../escape"))]:
            with self.assertRaises(Problem):
                self.space.call(op, token, data)
        self.clock.return_value = due - 1
        self.assertEqual(self.call("account_delete_cancel")["deletionState"], "active")
        self.assertEqual(self.call("account_export")["documents"], 1)
        due = self.call("account_delete_request", **self.request)["deletionDueAt"]
        self.clock.return_value = due
        self.assertEqual(self.call("capabilities")["deletionState"], "frozen")
        members = self.space.call("members", self.owner, {})["items"]
        member = next(item for item in members if item["id"] == self.me["id"])
        self.assertEqual(member["deletionState"], "frozen")
        for op in ["account_delete_cancel", "account_export", "pull"]:
            with self.assertRaises(Problem):
                self.call(op)
        with self.space.transaction() as c:
            self.assertEqual(c.execute("SELECT count(*) FROM docs").fetchone()[0], 3)
            self.assertEqual(c.execute("SELECT state FROM jobs WHERE id='next'").fetchone()[0], "cancelled")

    def test_deadline_survives_denial_restart_and_clock_rollback(self):
        due = self.call("account_delete_request", **self.request)["deletionDueAt"]
        self.clock.return_value = due
        with self.assertRaises(Problem):
            self.call("account_delete_cancel")
        self.clock.return_value = due - 10
        self.space = Workspace(self.root / "db", "cloud")
        self.assertEqual(self.call("capabilities")["deletionState"], "frozen")
        with self.assertRaises(Problem):
            self.call("account_delete_cancel")
        with self.space.transaction() as db:
            rows = db.execute("SELECT * FROM audit WHERE action='account_delete_cancel'").fetchall()
            self.assertEqual([row["result"] for row in rows], ["denied", "denied"])
            self.assertNotIn(self.key, str([tuple(row) for row in rows]))

    def test_subscription_denial_also_persists_freeze(self):
        due = self.call("account_delete_request", **self.request)["deletionDueAt"]
        self.clock.return_value = due
        with self.assertRaises(Problem):
            self.call("subscription_inbox")
        self.clock.return_value = due - 10
        with self.assertRaises(Problem):
            self.call("account_delete_cancel")
        self.assertEqual(self.call("capabilities")["deletionState"], "frozen")

    def test_schedule_suspended(self):
        from packages.foundation.automation import due
        with self.space.transaction() as c:
            c.execute("""INSERT INTO subscription_sources VALUES
                         ('s',?,'name','podcast','https://example.invalid','',1,1)""", (self.me["id"],))
            c.execute("INSERT INTO feed_rules VALUES('s',60,0,1,1,1,'',0)")
            self.assertIsNotNone(due(c, 1000))
        self.call("account_delete_request", **self.request)
        with self.space.transaction() as c:
            self.assertIsNone(due(c, 1000))
        self.call("account_delete_cancel")
        with self.space.transaction() as c:
            self.assertIsNotNone(due(c, 1000))
