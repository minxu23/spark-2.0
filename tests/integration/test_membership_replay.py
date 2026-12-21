import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

from packages.foundation.workspace import Problem, Workspace


class MembershipReplay(unittest.TestCase):
    owner = "synthetic-owner-" * 3

    def setUp(self):
        root = Path(self.enterContext(tempfile.TemporaryDirectory()))
        self.clock = self.enterContext(patch("packages.foundation.workspace.time.time", return_value=1000))
        self.root = root

    def start(self, mode):
        self.clock.side_effect = None
        self.clock.return_value = 1000
        self.space = Workspace(self.root / mode, mode, owner=self.owner, enabled=True)

    def admin(self, op, **data):
        return self.space.call(op, self.owner, data)

    def join(self, role="member"):
        ticket = self.admin("invite", role=role, seconds=10)
        return self.space.call("join", ticket["invitation"], {})

    def recover(self, member):
        ticket = self.admin("recover_member", id=member["id"])
        return self.space.call("recover_join", member["token"], {"invitation": ticket["invitation"]})

    def revision(self, target):
        return next(m["rev"] for m in self.admin("members")["items"] if m["id"] == target)

    def test_legacy_replay_after_restart(self):
        for mode in ("team", "cloud"):
            self.start(mode)
            member = self.join()
            target = member["id"]
            self.admin("revoke", id=target)
            fresh = self.recover(member)
            self.space = Workspace(self.space.path, self.space.mode, enabled=True)
            for extra in ({}, {"rev": 1}, {"rev": True}, {"rev": None}):
                with self.assertRaisesRegex(Problem, "revision_conflict"):
                    self.admin("revoke", id=target, **extra)
            self.space.call("capabilities", fresh["token"], {})
            current = self.revision(target)
            self.admin("revoke", id=target, rev=current)
            ticket = self.admin("recover_member", id=target, rev=self.revision(target))
            for extra in ({}, {"rev": 2}):
                with self.assertRaisesRegex(Problem, "revision_conflict"):
                    self.admin("recover_member", id=target, **extra)
            self.space.call("recover_join", fresh["token"], {"invitation": ticket["invitation"]})

    def test_share_replay(self):
        for mode in ("team", "cloud"):
            self.start(mode)
            member, other = self.join(), self.join()
            self.admin("put", id="doc", title="title", body="body", base=0, request="put")
            grant = dict(id="doc", scope="member", members=[member["id"], other["id"]])
            stale = self.admin("share", rev=1, **grant)["rev"]
            self.admin("revoke", id=member["id"])
            fresh = self.recover(member)
            with self.assertRaisesRegex(Problem, "revision_conflict"):
                self.admin("share", rev=stale, **grant)
            with self.assertRaisesRegex(Problem, "not_found"):
                self.space.call("read", fresh["token"], {"id": "doc"})
            row = self.space.call("read", other["token"], {"id": "doc"})
            self.assertEqual(row["rev"], stale + 1)

    def test_expiry_boundary(self):
        for mode in ("team", "cloud"):
            self.start(mode)
            guest = self.join("guest")
            self.clock.side_effect = [1009, 1010]
            self.admin("revoke", id=guest["id"])
            self.clock.side_effect = None
            self.clock.return_value = 1011
            events = self.admin("audit")["events"]
            self.assertEqual([(e["action"], e["at"]) for e in events if e["target"] == guest["id"]],
                             [("revoke", 1009)])

    def test_upgrade_after_legacy_recovery(self):
        for mode in ("team", "cloud"):
            self.start(mode)
            member = self.join()
            target = member["id"]
            initial = self.revision(target)
            self.assertEqual(initial, 1)
            with self.assertRaisesRegex(Problem, "revision_conflict"):
                self.admin("revoke", id=target, rev=True)
            self.admin("revoke", id=target, rev=initial)
            self.assertEqual(self.revision(target), 2)
            fresh = self.recover(member)
            # Simulate an older database with recovery history but no version table.
            with self.space.transaction() as db:
                db.execute("ALTER TABLE member_versions RENAME TO unused_versions")
            self.space = Workspace(self.space.path, mode, enabled=True)
            self.assertEqual(self.revision(target), 3)
            for extra in ({}, {"rev": initial}):
                with self.assertRaisesRegex(Problem, "revision_conflict"):
                    self.admin("revoke", id=target, **extra)
            self.space.call("capabilities", fresh["token"], {})
