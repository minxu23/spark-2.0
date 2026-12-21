import base64
import hashlib
import json
import secrets
import tempfile
import unittest
from pathlib import Path

from packages.foundation.tasks import MAX_CAPTION_BYTES
from packages.foundation.workspace import Problem, Workspace


class EpisodeCaptions(unittest.TestCase):
    def setUp(self):
        self.path = Path(self.enterContext(tempfile.TemporaryDirectory())) / "fixture.sqlite"
        self.owner = secrets.token_urlsafe(32)
        self.space = Workspace(self.path, "team", self.owner, enabled=True)
        ticket = self.space.call("invite", self.owner, {"role": "member"})["invitation"]
        self.member = self.space.call("join", ticket, {})["token"]

    def call(self, op, **data):
        return self.space.call(op, self.member, data)

    @staticmethod
    def result(raw=b"WEBVTT\r\n\r\n00:00.100 --> 00:01.222\r\nHello\r\n", fmt="vtt"):
        return dict(source="youtube", transcript="Hello", highlights="Hello",
                    rawTranscriptBase64=base64.b64encode(raw).decode("ascii"),
                    rawTranscriptFormat=fmt, rawTranscriptSHA256=hashlib.sha256(raw).hexdigest())

    def test_private_checkpoint_and_restart(self):
        key = self.call("submit", request="a", video="abcdefghijk")["id"]
        collected = self.result()
        self.space.step(lambda _: collected)
        self.space = Workspace(self.path, "team", enabled=True)
        self.assertNotIn("rawTranscriptBase64", self.call("status", id=key))
        self.space.step(lambda _: {"error": "model_unavailable"})
        failed = self.call("status", id=key)
        self.assertEqual(failed["rawTranscriptBase64"], collected["rawTranscriptBase64"])
        self.assertEqual(self.call("retry", id=key)["stage"], "summarize")
        requests = []

        def summarize(task):
            requests.append(task)
            return {"summary": "小结"}

        self.space.step(summarize)
        self.assertEqual(requests, [dict(version=1, stage="summarize", video="abcdefghijk",
                                         allowAudio=False, transcript="Hello")])
        done = self.call("status", id=key)
        self.assertEqual(done["state"], "done")
        for field, value in collected.items():
            self.assertEqual(done[field], value)
        self.assertNotIn("rawTranscript", json.dumps(self.call("jobs")))
        with self.assertRaisesRegex(Problem, "unknown_job"):
            self.space.call("status", self.owner, {"id": key})

    def test_invalid_group_keeps_collect_retryable(self):
        key = self.call("submit", request="b", video="abcdefghijk", allowAudio=True)["id"]
        for bad in [dict(rawTranscriptFormat="../txt"), dict(rawTranscriptSHA256="0" * 64),
                    dict(rawTranscriptBase64="!"), dict(rawTranscriptFormat=None),
                    dict(source="local_asr"), self.result(b"\xff"), self.result(b"\0"),
                    self.result(b"a" * (MAX_CAPTION_BYTES + 1))]:
            self.space.step(lambda _: {**self.result(), **bad})
            status = self.call("status", id=key)
            self.assertEqual((status["state"], status["stage"]), ("failed", "collect"))
            self.assertNotIn("rawTranscriptBase64", status)
            self.call("retry", id=key)
        self.space.step(lambda _: dict(self.result("合成原话".encode(), "txt"), source="local_asr"))
        self.space.step(lambda _: {"summary": "完成"})
        self.assertEqual(self.call("status", id=key)["rawTranscriptFormat"], "txt")

    def test_maximum_raw_bytes_bypass_summary_input(self):
        key = self.call("submit", request="limit", video="abcdefghijk")["id"]
        raw = b"a" * MAX_CAPTION_BYTES
        self.space.step(lambda _: self.result(raw, "txt"))
        sizes = []

        def summarize(task):
            sizes.append(len(json.dumps(task, ensure_ascii=False).encode()))
            return {"summary": "完成"}

        self.space.step(summarize)
        self.assertEqual(len(sizes), 1)
        self.assertLess(sizes[0], 1024)
        result = self.call("status", id=key)
        self.assertEqual(base64.b64decode(result["rawTranscriptBase64"]), raw)
        self.assertLess(len(json.dumps(result, ensure_ascii=False).encode()), 64 * 1024 * 1024)

    def test_oversize_summary_input_does_not_create_an_unusable_checkpoint(self):
        key = self.call("submit", request="escaped", video="abcdefghijk")["id"]
        self.space.step(lambda _: dict(self.result(), transcript="文" * 5_600_000))
        result = self.call("status", id=key)
        self.assertEqual((result["state"], result["stage"]), ("failed", "collect"))
        self.assertNotIn("rawTranscriptBase64", result)

    def test_cancelled_collection_does_not_publish(self):
        key = self.call("submit", request="c", video="abcdefghijk")["id"]

        def cancel(_):
            self.call("cancel", id=key)
            return self.result()

        self.space.step(cancel)
        self.assertEqual(self.call("status", id=key)["state"], "cancelled")
        self.call("retry", id=key)
        self.space.step(lambda _: dict(source="youtube", transcript="legacy", highlights="legacy"))
        self.space.step(lambda _: {"summary": "小结"})
        done = self.call("status", id=key)
        self.assertEqual(done["state"], "done")
        self.assertNotIn("rawTranscriptBase64", done)
