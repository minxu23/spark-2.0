"""Replay Stage 17 G3 on isolated Team and Cloud v1 HTTP handlers."""

import base64
import hashlib
import secrets
import tempfile
import unittest
from pathlib import Path
from unittest.mock import Mock

import test_membership_service
from packages.foundation.workspace import Workspace


VIDEO = "Stg17_-Test"
OPTIONS = dict(video=VIDEO, allowAudio=False)
SUBMISSION = dict(OPTIONS, request="g3-confirmed")
TERMS = dict(result="private", paidModel=False, audioUploadBytes=0, modelCost=0)
TRANSCRIPT = "合成节目原段。"
HIGHLIGHTS = "合成要点。"
SUMMARY = "合成摘要。"
CAPTION = "WEBVTT\n\n00:00:00.000 --> 00:00:01.000\n合成节目原段。\n".encode()
ORIGINAL = dict(
    rawTranscriptBase64=base64.b64encode(CAPTION).decode("ascii"),
    rawTranscriptFormat="vtt",
    rawTranscriptSHA256=hashlib.sha256(CAPTION).hexdigest(),
)
QUEUED_ACTIONS = ("status", "pause", "cancel")


class G3Replay:
    serve = test_membership_service.MembershipService.serve
    post = test_membership_service.MembershipService.post

    def setUp(self):
        root = Path(self.enterContext(tempfile.TemporaryDirectory(prefix="spark-g3-")))
        self.owner = secrets.token_urlsafe(32)
        self.space = Workspace(root / "jobs.sqlite", self.mode, owner=self.owner, enabled=True, quota=2)
        self.server = self.enterContext(self.serve(self.space))
        member = self.join()
        self.member = member["id"]
        self.primary = member["token"]
        self.paired = self.pair(member)
        other = self.join()
        self.other = (other["token"], self.pair(other))
        self.worker = Mock(spec=["run"])

    def call(self, operation, token, **payload):
        code, body = self.post(self.server, operation, token, **payload)
        self.assertEqual(code, 200, operation)
        return body

    def join(self):
        invite = self.call("invite", self.owner, role="member")
        return self.call("join", invite["invitation"])

    def pair(self, member):
        ticket = self.call("pair", member["token"])
        return self.call("redeem", ticket["pairing"], label="G3 synthetic device")["token"]

    def assert_remaining(self, expected):
        for paired, token in ((False, self.primary), (True, self.paired)):
            with self.subTest(paired=paired, remaining=expected):
                caps = self.call("capabilities", token)
                self.assertEqual(
                    (caps["version"], caps["service"], caps["member"], caps["role"]),
                    (1, self.mode, self.member, "member"),
                )
                self.assertIs(caps["paired"], paired)
                self.assertIs(caps["episode"], True)
                self.assertIs(caps["taskExecution"], True)
                self.assertIs(caps["jobPause"], True)
                self.assertEqual(caps["episodeTerms"], TERMS)
                self.assertEqual(caps["remaining"], expected)

    def assert_state(self, key, state, stage, reason, actions, after=0):
        primary = self.call("status", self.primary, id=key)
        self.assertEqual(self.call("status", self.paired, id=key), primary)
        for token in (self.primary, self.paired):
            listed, = self.call("jobs", token)["items"]
            self.assertEqual(listed["request"], SUBMISSION["request"])
            self.assertEqual(listed["allowAudio"], OPTIONS["allowAudio"])
            for field in ("id", "state", "stage", "video", "revision", "execution"):
                self.assertEqual(listed[field], primary[field], field)
        self.assertEqual((primary["id"], primary["state"], primary["stage"], primary["video"]),
                         (key, state, stage, VIDEO))
        self.assertGreater(primary["revision"], after)
        execution = primary["execution"]
        self.assertEqual((execution["location"], execution["waitReason"]), (self.mode, reason))
        self.assertCountEqual(execution["actions"], actions)
        return primary

    def assert_private(self, key, target):
        for token in self.other:
            self.assertEqual(self.call("jobs", token)["items"], [])
            self.assertEqual(self.call("capabilities", token)["remaining"], 2)
            for op in ("status", "pause", "resume", "cancel", "retry"):
                self.assertEqual(self.post(self.server, op, token, id=key),
                                 (404, {"error": "unknown_job"}))
            self.assertEqual(self.post(self.server, "reader", token, **target),
                             (404, {"error": "not_found"}))

    def replay(self, submitter, receiver, original):
        self.assert_remaining(2)
        preview = self.call("preview", submitter, **OPTIONS)
        self.assertEqual(preview, self.call("preview", receiver, **OPTIONS))
        expected_preview = dict(OPTIONS, **TERMS, service=self.mode, sends=["video", "allowAudio"],
                                remaining=2, downloadBytes=None, policy="captions_only")
        self.assertEqual({field: preview[field] for field in expected_preview}, expected_preview)

        # Dismiss the preview without confirming. There is no server-side cancellation request.
        for token in (submitter, receiver):
            self.assertEqual(self.call("jobs", token)["items"], [])
        self.assertFalse(self.space.step(self.worker))
        self.worker.run.assert_not_called()
        self.assert_remaining(2)

        # Confirm from the preview snapshot, discard the first receipt, and replay on the other client.
        confirmed = {field: preview[field] for field in OPTIONS}
        self.call("submit", submitter, request=SUBMISSION["request"], **confirmed)
        persisted, = self.call("jobs", submitter)["items"]
        key = persisted["id"]
        self.assertTrue(key)
        target = dict(kind="job", id=key)
        queued = self.assert_state(key, "queued", "collect", "queued", QUEUED_ACTIONS)
        self.assertEqual(self.call("submit", receiver, **SUBMISSION), queued)
        changed = dict(SUBMISSION, allowAudio=True)
        self.assertEqual(self.post(self.server, "submit", receiver, **changed),
                         (409, {"error": "request_changed"}))
        self.assert_remaining(1)
        self.assert_private(key, target)

        paused = self.call("pause", receiver, id=key)
        self.assertEqual(paused, self.assert_state(
            key, "paused", "collect", "paused", ("status", "resume", "cancel"), queued["revision"],
        ))
        self.assertFalse(self.space.step(self.worker))
        self.worker.run.assert_not_called()
        self.assert_remaining(1)
        resumed = self.call("resume", submitter, id=key)
        self.assertEqual(resumed, self.assert_state(
            key, "queued", "collect", "queued", QUEUED_ACTIONS, paused["revision"],
        ))
        self.assert_remaining(1)

        self.worker.run.return_value = dict(
            transcript=TRANSCRIPT, highlights=HIGHLIGHTS, source="youtube", **original,
        )
        self.assertTrue(self.space.step(self.worker))
        collected = self.assert_state(
            key, "queued", "summarize", "queued", QUEUED_ACTIONS, resumed["revision"],
        )
        cancelled = self.call("cancel", receiver, id=key)
        self.assertEqual(cancelled, self.assert_state(
            key, "cancelled", "summarize", "", ("status", "retry"), collected["revision"],
        ))
        for token in (submitter, receiver):
            self.assertEqual(self.post(self.server, "reader", token, **target),
                             (404, {"error": "not_found"}))
        self.assertFalse(self.space.step(self.worker))
        self.assertEqual(self.worker.run.call_count, 1)
        self.assertEqual(self.call("submit", submitter, **SUBMISSION), cancelled)
        self.assert_remaining(1)

        retry = self.call("retry", submitter, id=key)
        self.assertEqual(retry, self.assert_state(
            key, "queued", "summarize", "queued", QUEUED_ACTIONS, cancelled["revision"],
        ))
        self.assert_remaining(0)
        self.assertEqual(self.post(self.server, "submit", receiver, **dict(SUBMISSION, request="g3-new")),
                         (429, {"error": "quota_exhausted"}))
        self.worker.run.return_value = dict(summary=SUMMARY)
        self.assertTrue(self.space.step(self.worker))
        done = self.assert_state(key, "done", "summarize", "", ("status", "reader"), retry["revision"])
        self.assertEqual(self.call("submit", receiver, **SUBMISSION), done)
        self.assertFalse(self.space.step(self.worker))
        self.assertEqual(
            [invocation.args[0] for invocation in self.worker.run.call_args_list],
            [dict(OPTIONS, version=1, stage="collect", transcript=None),
             dict(OPTIONS, version=1, stage="summarize", transcript=TRANSCRIPT)],
        )
        self.assertEqual({field: done[field] for field in ORIGINAL if field in done}, original)
        self.assertEqual((done["transcript"], done["summary"], done["highlights"], done["source"]),
                         (TRANSCRIPT, SUMMARY, HIGHLIGHTS, "youtube"))

        result = self.call("reader", submitter, **target)
        self.assertEqual(self.call("reader", receiver, **target), result)
        self.assertEqual({field: result[field] for field in target}, target)
        self.assertEqual((result["owner"], result["rev"], result["body"], result["summary"]),
                         (self.member, done["revision"], TRANSCRIPT, SUMMARY))
        self.assert_remaining(0)
        self.assert_private(key, target)

    def test_primary_to_paired_with_original(self):
        self.replay(self.primary, self.paired, ORIGINAL)

    def test_paired_to_primary_without_original(self):
        self.replay(self.paired, self.primary, {})


class TeamG3Jobs(G3Replay, unittest.TestCase):
    mode = "team"


class CloudG3Jobs(G3Replay, unittest.TestCase):
    mode = "cloud"
