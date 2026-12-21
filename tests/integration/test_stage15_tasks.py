"""Stage 15 task contracts over paired Team and Cloud HTTP sessions."""

import secrets
import tempfile
import unittest
from pathlib import Path
from unittest.mock import Mock, patch

import test_membership_service
from packages.foundation.workspace import Workspace


PROJECT = Path(__file__).resolve().parents[2]
VIDEO = "Stg15_-Test"
TRANSCRIPT = "合成文稿第一段。\n\n合成文稿第二段。"
HIGHLIGHTS = "合成要点"
SUMMARY = "合成摘要"
SUBMISSION = dict(request="stage15-task", video=VIDEO, allowAudio=False)
COLLECTED = dict(transcript=TRANSCRIPT, highlights=HIGHLIGHTS, source="youtube")


class Stage15Tasks:
    serve = test_membership_service.MembershipService.serve
    post = test_membership_service.MembershipService.post

    def setUp(self):
        scratch = PROJECT / ".local"
        self.assertEqual(scratch.resolve(), scratch)
        scratch.mkdir(exist_ok=True)
        root = Path(self.enterContext(tempfile.TemporaryDirectory(prefix="stage15-", dir=scratch)))
        self.owner = secrets.token_urlsafe(32)
        self.space = Workspace(root / "tasks.sqlite", self.mode, owner=self.owner, enabled=True, quota=8)
        self.server = self.enterContext(self.serve(self.space))
        self.member = self.join()
        self.device = self.pair(self.member)
        self.token = self.device["token"]

    def call(self, operation, token, **payload):
        status, body = self.post(self.server, operation, token, **payload)
        self.assertEqual(status, 200, f"{operation}: {body}")
        return body

    def join(self):
        invite = self.call("invite", self.owner, role="member")
        return self.call("join", invite["invitation"])

    def pair(self, member):
        ticket = self.call("pair", member["token"])
        return self.call("redeem", ticket["pairing"], label="Stage 15 fixture")

    def assert_job(self, row, key, state, stage, reason, allowed):
        self.assertEqual((row["id"], row["video"], row["state"], row["stage"]),
                         (key, VIDEO, state, stage))
        execution = row["execution"]
        self.assertEqual(execution["location"], self.mode)
        self.assertEqual(execution["waitReason"], reason)
        actions = execution["actions"]
        self.assertIsInstance(actions, list)
        self.assertCountEqual(actions, allowed)

    def assert_state(self, key, state, stage, reason, actions):
        status = self.call("status", self.token, id=key)
        listed, = self.call("jobs", self.token)["items"]
        for surface, row in (("status", status), ("jobs", listed)):
            with self.subTest(surface=surface, state=state, reason=reason):
                self.assert_job(row, key, state, stage, reason, actions)
        self.assertEqual(status.get("execution"), listed.get("execution"))
        return status

    def step(self, **result):
        processor = Mock(spec=["run"])
        processor.run.return_value = result
        self.assertTrue(self.space.step(processor))
        processor.run.assert_called_once()
        return processor.run.call_args.args[0]

    def test_same_request_across_sessions_consumes_one_slot(self):
        primary = self.member["token"]
        with patch.object(self.space, "quota", 1):
            key = self.call("submit", primary, **SUBMISSION)["id"]
            self.assertEqual(self.call("submit", self.token, **SUBMISSION)["id"], key)
            self.assert_state(key, "queued", "collect", "queued", {"status", "pause", "cancel"})
            self.step(**COLLECTED)
            self.assertEqual(self.call("status", self.token, id=key)["stage"], "summarize")
            self.step(summary=SUMMARY)
            replay = self.call("submit", self.token, **SUBMISSION)
            self.assertEqual((replay["id"], replay["state"]), (key, "done"))
            result = dict(kind="job", id=key)
            first = self.call("reader", primary, **result)
            self.assertEqual((first["body"], first["summary"]), (TRANSCRIPT, SUMMARY))
            self.assertEqual(first, self.call("reader", self.token, **result))
            self.assertEqual(self.post(self.server, "submit", primary, **dict(SUBMISSION, allowAudio=True))[0], 409)
            self.assertEqual(self.post(self.server, "submit", primary, **dict(SUBMISSION, request="new"))[0], 429)
            with self.space.transaction() as db:
                self.assertEqual(db.execute("SELECT count(*) FROM audit WHERE action='submit'").fetchone()[0], 1)
            processor = Mock(spec=["run"])
            self.assertFalse(self.space.step(processor))
            processor.run.assert_not_called()

    def test_legacy_empty_content_and_quota(self):
        key = self.call("submit", self.token, **SUBMISSION)["id"]
        with self.space.transaction() as db:
            db.execute("UPDATE jobs SET state='running', transcript='' WHERE id=?", (key,))
        self.assert_state(key, "running", "collect", "", {"status", "pause", "cancel"})
        with self.space.transaction() as db:
            db.execute("UPDATE jobs SET state='done', transcript=' ', summary='  ' WHERE id=?", (key,))
        self.assert_state(key, "done", "summarize", "", {"status"})
        with self.space.transaction() as db:
            db.execute("UPDATE jobs SET state='failed' WHERE id=?", (key,))
        with patch.object(self.space, "quota", 1):
            self.assert_state(key, "failed", "summarize", "quota_exhausted", {"status"})

    def test_paired_capabilities(self):
        capabilities = self.call("capabilities", self.token)
        self.assertEqual((capabilities["service"], capabilities["member"]),
                         (self.mode, self.member["id"]))
        self.assertIs(capabilities["paired"], True)
        self.assertIs(capabilities["taskExecution"], True)

    def test_task_lifecycle_keeps_the_collected_manuscript(self):
        queued = {"status", "pause", "cancel"}
        submitted = self.call("submit", self.token, **SUBMISSION)
        key = submitted["id"]
        self.assertTrue(key)
        with self.subTest(surface="submit"):
            self.assert_job(submitted, key, "queued", "collect", "queued", queued)
        self.assert_state(key, "queued", "collect", "queued", queued)

        with patch.object(self.space, "enabled", False):
            self.assert_state(key, "queued", "collect", "worker_disabled", {"status", "cancel"})
        self.assertEqual(self.call("pause", self.token, id=key)["state"], "paused")
        self.assert_state(key, "paused", "collect", "paused", {"status", "resume", "cancel"})
        processor = Mock()
        self.assertFalse(self.space.step(processor))
        processor.assert_not_called()
        self.assertEqual(self.call("resume", self.token, id=key)["state"], "queued")
        self.assert_state(key, "queued", "collect", "queued", queued)

        collected = self.step(**COLLECTED)
        self.assertEqual((collected["stage"], collected["video"]), ("collect", VIDEO))
        self.assert_state(key, "queued", "summarize", "queued", queued)

        # Capture replies during the active stage and assert outside the worker's exception handler.
        replies = []

        def cancel_during_summary(task):
            replies.append(self.post(self.server, "cancel", self.token, id=key))
            replies.append(self.post(self.server, "status", self.token, id=key))
            replies.append(self.post(self.server, "jobs", self.token))
            return dict(summary="被取消的摘要")

        self.assertTrue(self.space.step(cancel_during_summary))
        cancel, status, jobs = replies
        for surface, (code, body) in (("cancel", cancel), ("status", status), ("jobs", jobs)):
            with self.subTest(surface=surface, state="cancelling"):
                self.assertEqual(code, 200)
                if surface == "jobs":
                    body, = body["items"]
                self.assert_job(body, key, "cancelling", "summarize", "cancel_requested", {"status"})
        self.assert_state(key, "cancelled", "summarize", "", {"status", "retry"})

        retried = self.call("retry", self.token, id=key)
        with self.subTest(surface="retry"):
            self.assert_job(retried, key, "queued", "summarize", "queued", queued)
        summarize = self.step(error="model_unavailable")
        self.assertEqual((summarize["stage"], summarize["video"], summarize["transcript"]),
                         ("summarize", VIDEO, TRANSCRIPT))
        failed = self.assert_state(key, "failed", "summarize", "model_unavailable", {"status", "retry"})
        self.assertEqual(failed["error"], "model_unavailable")
        self.assertEqual(failed["transcript"], TRANSCRIPT)

        self.call("retry", self.token, id=key)
        self.assertEqual(self.step(summary=SUMMARY), summarize)
        done = self.assert_state(key, "done", "summarize", "", {"status", "reader"})
        self.assertEqual((done["transcript"], done["summary"]), (TRANSCRIPT, SUMMARY))

    def test_reader_video_and_job_access_after_revocation(self):
        key = self.call("submit", self.token, **SUBMISSION)["id"]
        self.step(**COLLECTED)
        self.step(summary=SUMMARY)
        target = dict(kind="job", id=key)
        opened = self.call("reader", self.token, **target)
        self.assertEqual({field: opened[field] for field in (*target, "body", "summary")},
                         dict(**target, body=TRANSCRIPT, summary=SUMMARY))
        with self.subTest(surface="reader", field="video"):
            self.assertEqual(opened["video"], VIDEO)
            self.assertRegex(opened["video"], r"\A[A-Za-z0-9_-]{11}\Z")

        by_id = [(op, {"id": key}) for op in ("status", "pause", "resume", "cancel", "retry")]
        other_device = self.pair(self.join())["token"]
        for operation, payload in by_id + [("reader", target)]:
            with self.subTest(actor="other paired member", operation=operation):
                error = "not_found" if operation == "reader" else "unknown_job"
                self.assertEqual(self.post(self.server, operation, other_device, **payload),
                                 (404, {"error": error}))
        self.assertEqual(self.call("jobs", other_device)["items"], [])

        operations = by_id + [("reader", target), ("jobs", {}), ("submit", SUBMISSION)]
        self.assertEqual(self.call("unpair", self.member["token"], id=self.device["id"]),
                         {"revoked": True})
        self.assert_revoked(self.token, operations, "unpair")
        self.assertEqual(self.call("reader", self.member["token"], **target), opened)
        replacement = self.pair(self.member)["token"]
        self.assertEqual(self.call("reader", replacement, **target), opened)
        self.assertEqual(self.call("revoke", self.owner, id=self.member["id"]), {"revoked": True})
        self.assert_revoked(replacement, operations, "revoke")

    def assert_revoked(self, token, operations, revoked_by):
        for operation, payload in operations:
            with self.subTest(revoked_by=revoked_by, operation=operation):
                self.assertEqual(self.post(self.server, operation, token, **payload),
                                 (403, {"error": "access_denied"}))


class TeamStage15Tasks(Stage15Tasks, unittest.TestCase):
    mode = "team"


class CloudStage15Tasks(Stage15Tasks, unittest.TestCase):
    mode = "cloud"
