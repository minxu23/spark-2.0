"""14B service permissions on temporary Team and Cloud workspaces."""

import secrets
import tempfile
import unittest
from pathlib import Path

from packages.foundation.workspace import Problem, Workspace
from servers.service import Session


VIDEO = "abcdefghijk"
BODY = "Synthetic reading material."
QUOTA = 8


class RoleMatrix:
    def setUp(self):
        root = Path(self.enterContext(tempfile.TemporaryDirectory()))
        token = secrets.token_urlsafe(32)
        # Enable task APIs without starting a worker or subscription scheduler.
        self.space = Workspace(root / "roles.sqlite", self.mode, owner=token,
                               enabled=True, quota=QUOTA)
        self.owner = Session(self.space, token)
        self.member_info = self.join("member")
        self.guest_info = self.join("guest")
        self.member = Session(self.space, self.member_info["token"])
        self.guest = Session(self.space, self.guest_info["token"])
        self.owner_device, self.owner_device_id = self.pair(self.owner, "owner device")
        self.member_device, self.member_device_id = self.pair(self.member, "member device")

    def join(self, role):
        invitation = self.owner("invite", role=role)["invitation"]
        return self.space.call("join", invitation, {})

    def pair(self, primary, label):
        pairing = primary("pair")["pairing"]
        device = self.space.call("redeem", pairing, {"label": label})
        return Session(self.space, device["token"]), device["id"]

    def reject(self, session, operation, code, reason, **payload):
        with self.assertRaises(Problem) as error:
            session(operation, **payload)
        self.assertEqual((error.exception.code, error.exception.reason), (code, reason))

    def test_capabilities_and_subscription_lists(self):
        owner_source = self.owner("subscription_save", kind="podcast", name="Owner podcast",
                                  url="https://feeds.example.invalid/owner")
        member_source = self.member("subscription_save", kind="info", name="Member feed",
                                    url="https://feeds.example.invalid/member")
        workspace = self.owner("capabilities")["workspace"]
        self.assertTrue(workspace)
        for role, primary, device, identity, source in (
            ("owner", self.owner, self.owner_device, "owner", owner_source),
            ("member", self.member, self.member_device, self.member_info["id"], member_source),
            ("guest", self.guest, None, self.guest_info["id"], None),
        ):
            credentials = ((False, primary), (True, device)) if device else ((False, primary),)
            for paired, session in credentials:
                with self.subTest(role=role, paired=paired):
                    capabilities = session("capabilities")
                    expected = dict(service=self.mode, workspace=workspace, member=identity,
                                    role=role, paired=paired, quota=QUOTA, remaining=QUOTA,
                                    subscriptionSources=source is not None and not paired,
                                    subscriptionAutomation=source is not None and not paired,
                                    episode=role != "guest", jobBatch=role != "guest",
                                    jobPause=role != "guest")
                    self.assertEqual({key: capabilities[key] for key in expected}, expected)
                    if source is not None and not paired:
                        self.assertEqual(session("subscription_sources"), {"sources": [source]})
                        inbox = session("subscription_inbox")
                        self.assertEqual([item["id"] for item in inbox["sources"]], [source["id"]])
                        self.assertEqual(inbox["items"], [])
                    else:
                        self.reject(session, "subscription_sources", 403,
                                    "primary_only" if paired else "access_denied")
                        self.reject(session, "subscription_inbox", 403, "access_denied")

    def test_source_changes_require_own_primary_credentials(self):
        data = dict(kind="info", name="Private", url="https://feeds.example.invalid/private")
        source = self.owner("subscription_save", **data)
        key = dict(id=source["id"], revision=source["revision"])
        for session, reason in [(self.owner_device, "primary_only"), (self.member_device, "primary_only"),
                                (self.guest, "access_denied")]:
            self.reject(session, "subscription_save", 403, reason, **data)
            self.reject(session, "subscription_unsubscribe", 403, reason, **key)
        self.reject(self.member, "subscription_save", 404, "source_not_found",
                    **key, **dict(data, name="Changed"))
        self.reject(self.member, "subscription_unsubscribe", 404, "source_not_found", **key)
        self.assertEqual(self.owner("subscription_sources"), {"sources": [source]})
        self.assertEqual(self.member("subscription_sources"), {"sources": []})

    def test_task_preview_reports_audio_consent_and_cost(self):
        for role, session in (("owner", self.owner), ("owner device", self.owner_device),
                              ("member", self.member), ("member device", self.member_device)):
            for consent, policy, audio in (
                ({}, "captions_only", False),
                ({"allowAudio": False}, "captions_only", False),
                ({"allowAudio": True}, "captions_then_confirmed_absence", True),
            ):
                with self.subTest(role=role, consent=consent):
                    self.assertEqual(session("preview", video=VIDEO, **consent), dict(
                        video=VIDEO, allowAudio=audio, service=self.mode, policy=policy,
                        sends=["video", "allowAudio"], result="private", remaining=QUOTA,
                        paidModel=False, modelCost=0, audioUploadBytes=0, downloadBytes=None,
                    ))
            self.reject(session, "preview", 400, "invalid_request", video=VIDEO, allowAudio="true")
            self.assertEqual(session("jobs"), {"items": []})
            self.assertEqual(session("capabilities")["remaining"], QUOTA)
        for consent in (False, True):
            self.reject(self.guest, "preview", 403, "read_only", video=VIDEO, allowAudio=consent)

    def test_task_submission_control_and_account_isolation(self):
        owner_job = self.owner_device("submit", video=VIDEO, request="owner-job")
        member_job = self.member_device("submit", video=VIDEO, request="member-job", allowAudio=True)
        for primary, device, foreign, foreign_device, job, request, audio in (
            (self.owner, self.owner_device, self.member, self.member_device,
             owner_job, "owner-job", False),
            (self.member, self.member_device, self.owner, self.owner_device,
             member_job, "member-job", True),
        ):
            with self.subTest(role=primary("capabilities")["role"]):
                key = job["id"]
                self.assertEqual(job["state"], "queued")
                self.assertEqual(primary("submit", video=VIDEO, request=request,
                                         allowAudio=audio), job)
                for session in (primary, device):
                    self.assertEqual(session("status", id=key), job)
                    listed, = session("jobs")["items"]
                    self.assertEqual(listed["id"], key)
                    self.assertIs(listed["allowAudio"], audio)
                    self.assertEqual(session("capabilities")["remaining"], QUOTA - 1)
                for actor, code, reason in ((foreign, 404, "unknown_job"),
                                            (foreign_device, 404, "unknown_job"),
                                            (self.guest, 403, "read_only")):
                    for operation in ("status", "pause", "resume", "cancel", "retry"):
                        with self.subTest(operation=operation, reason=reason):
                            self.reject(actor, operation, code, reason, id=key)
                    self.reject(actor, "job_batch", code, reason, action="pause",
                                items=[dict(id=key, revision=job["revision"])])
                self.assertEqual(primary("status", id=key), job)
                paused = device("pause", id=key)
                self.assertEqual(paused["state"], "paused")
                resumed, = device("job_batch", action="resume",
                                  items=[dict(id=key, revision=paused["revision"])])["items"]
                self.assertEqual((resumed["id"], resumed["state"]), (key, "queued"))
                self.assertEqual(device("cancel", id=key)["state"], "cancelled")
                self.assertEqual(device("retry", id=key)["state"], "queued")

        self.reject(self.guest, "jobs", 403, "read_only")
        self.reject(self.guest, "submit", 403, "read_only", video=VIDEO, request="guest-job")
        self.assertEqual(len(self.owner("jobs")["items"]), 1)
        self.assertEqual(len(self.member("jobs")["items"]), 1)

    def test_device_management_and_revocation(self):
        for role, primary, device, own_id, foreign_id in (
            ("owner", self.owner, self.owner_device, self.owner_device_id, self.member_device_id),
            ("member", self.member, self.member_device, self.member_device_id, self.owner_device_id),
        ):
            with self.subTest(role=role):
                self.assertEqual([item["id"] for item in primary("devices")["items"]], [own_id])
                self.reject(primary, "unpair", 404, "unknown_device", id=foreign_id)
                for session, reason in ((device, "primary_only"), (self.guest, "read_only")):
                    for operation in ("pair", "devices"):
                        self.reject(session, operation, 403, reason)
                    self.reject(session, "unpair", 403, reason, id=own_id)
                self.reject(device, "invite", 403, "primary_only", role="member")
                self.reject(device, "revoke", 403, "primary_only", id=self.guest_info["id"])

        for primary, device, key in ((self.owner, self.owner_device, self.owner_device_id),
                                     (self.member, self.member_device, self.member_device_id)):
            self.assertEqual(primary("unpair", id=key), {"revoked": True})
            self.assertEqual(primary("devices"), {"items": [], "requests": []})
            self.reject(device, "capabilities", 403, "access_denied")
            self.reject(device, "jobs", 403, "access_denied")

    def test_reading_share_and_access_removal(self):
        key = "owner-reading"
        doc = self.owner_device("put", id=key, title="Reading sample", body=BODY,
                                base=0, request="reading-sample")
        target = dict(kind="doc", id=key)
        grant = dict(id=key, rev=doc["rev"], scope="member",
                     members=[self.member_info["id"], self.guest_info["id"]])
        recipients = (self.member, self.member_device, self.guest)
        for session in recipients:
            self.reject(session, "reader", 404, "not_found", **target)
            self.assertEqual(session("shelf")["items"], [])
        self.reject(self.owner_device, "share", 403, "primary_only", **grant)
        shared = self.owner("share", **grant)
        for session in (self.owner, self.owner_device, *recipients):
            self.assertEqual(session("reader", **target)["body"], BODY)
            self.assertEqual([item["id"] for item in session("shelf")["items"]], [key])

        self.owner("share", id=key, rev=shared["rev"], scope="private")
        for session in recipients:
            self.reject(session, "reader", 404, "not_found", **target)
            self.assertEqual(session("shelf")["items"], [])
        self.assertEqual(self.owner_device("reader", **target)["body"], BODY)


class TeamRoleMatrix(RoleMatrix, unittest.TestCase):
    mode = "team"


class CloudRoleMatrix(RoleMatrix, unittest.TestCase):
    mode = "cloud"
