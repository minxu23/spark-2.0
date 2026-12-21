import unittest

from packages.foundation.client import Replica, identity
from packages.foundation.workspace import Problem


class ReplicaValidation(unittest.TestCase):
    def setUp(self):
        self.remote = dict(id="a", owner="me", rev=1, title="new", body="remote",
                           archived=False, attachments=[])
        self.replica = Replica(":memory:", self.call)
        self.addCleanup(self.replica.db.close)
        self.replica.edit("a", "old", "draft")

    def call(self, op, **kwargs):
        if op == "capabilities":
            return dict(version=1, workspace="team", member="me")
        self.assertEqual(op, "read")
        return self.remote

    def test_version_type(self):
        for version in (True, 1.0, "1", 2):
            with self.subTest(version=repr(version)), self.assertRaises(Problem):
                identity(lambda op: dict(version=version, workspace="team", member="me"))

    def test_wrong_document(self):
        self.remote["id"] = "b"
        for keep in (True, False):
            with self.subTest(keep=keep), self.assertRaises(Problem):
                self.replica.resolve("a", 1, keep_local=keep)
        self.assertEqual(self.replica.draft("a"), ("old", "draft", 0))

    def test_bad_attachment(self):
        self.remote["attachments"] = [dict(name="a.txt", data="YQ==", sha256="0"*64)]
        with self.assertRaises(Problem):
            self.replica.resolve("a", 1, keep_local=False)
        self.assertEqual(self.replica.draft("a"), ("old", "draft", 0))
        self.assertEqual(self.replica.attachments("a"), [])

    def test_accept_remote(self):
        self.replica.resolve("a", 1, keep_local=False)
        self.assertEqual(self.replica.draft("a"), ("new", "remote", 1))
