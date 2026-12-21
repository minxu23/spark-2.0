import base64
import hashlib
import secrets
import tempfile
import unittest
from pathlib import Path

from packages.foundation.workspace import Workspace


class ASRReuse(unittest.TestCase):
    def setUp(self):
        self.path = Path(self.enterContext(tempfile.TemporaryDirectory())) / "test.sqlite"
        self.owner = secrets.token_urlsafe(32)
        self.space = Workspace(self.path, "team", self.owner, enabled=True)
        ticket = self.space.call("invite", self.owner, {"role": "member"})["invitation"]
        self.member = self.space.call("join", ticket, {})["token"]
        raw = b"hello\r\n"
        self.result = dict(source="local_asr", transcript="hello", highlights="hello",
                           rawTranscriptBase64=base64.b64encode(raw).decode(),
                           rawTranscriptFormat="txt", rawTranscriptSHA256=hashlib.sha256(raw).hexdigest(),
                           asrVerified="1")

    def submit(self, audio=True, video="abcdefghijk", token=None):
        return self.space.call("submit", token or self.member, dict(
            request=secrets.token_hex(8), video=video, allowAudio=audio))["id"]

    def collect(self):
        key = self.submit()
        self.space.step(lambda task: self.result)
        return key

    def miss(self, **kwargs):
        self.submit(**kwargs)
        stages = []
        self.space.step(lambda task: stages.append(task["stage"]) or {"error": "captions_incomplete"})
        self.assertEqual(stages, ["collect"])

    def test_restart_private_copy_and_quota(self):
        self.collect()
        self.space.step(lambda task: {"summary": "old"})
        self.space = Workspace(self.path, "team", enabled=True)
        self.miss(token=self.owner)
        self.miss(audio=False)
        self.miss(video="abcdefghijz")
        key = self.submit()
        stages = []
        for _ in range(2):
            self.space.step(lambda task: stages.append(task["stage"]) or {"summary": "new"})
        self.assertEqual(stages, ["summarize"])
        status = self.space.call("status", self.member, {"id": key})
        self.assertEqual(status["summary"], "new")
        for field, value in self.result.items():
            if field != "asrVerified":
                self.assertEqual(status[field], value)
        with self.space.transaction() as db:
            actions = [r[0] for r in db.execute("SELECT action FROM audit WHERE target=?", (key,))]
            self.assertCountEqual(actions, ["submit", "collect", "asr_reused", "summarize", "done"])

    def test_legacy_and_wrong_types(self):
        self.result.pop("asrVerified")
        for value in (None, True, 1, "true", "0"):
            if value is not None:
                self.result["asrVerified"] = value
            self.collect()
            self.space.step(lambda task: {"summary": "old"})
            self.miss()

    def test_cancelled_checkpoint(self):
        key = self.collect()
        self.space.call("cancel", self.member, {"id": key})
        self.miss()

    def test_partial_manuscript_does_not_reuse_intact_original(self):
        key = self.collect()
        self.space.step(lambda task: {"summary": "old"})
        with self.space.transaction() as db:
            db.execute("UPDATE jobs SET transcript='hel' WHERE id=?", (key,))
        self.miss()

    def test_corrupted_or_missing_original(self):
        key = self.collect()
        self.space.step(lambda task: {"summary": "old"})
        with self.space.transaction() as db:
            db.execute("UPDATE job_captions SET body=? WHERE job=?", (b"truncated", key))
        self.miss()
        self.result = {k:v for k,v in self.result.items() if not k.startswith("raw")}
        self.collect()
        self.space.step(lambda task: {"summary": "old"})
        self.miss()
