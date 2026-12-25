"""14B permission and 14C v1 wire parity over isolated Team and Cloud HTTP handlers."""

import base64
import hashlib
import os
import re
import secrets
import tempfile
import unittest
from datetime import datetime, timezone
from pathlib import Path
from unittest.mock import patch

import test_membership_service
from test_reader import mark, reading_change
from packages.foundation.workspace import Workspace


PROJECT = Path(__file__).resolve().parents[2]
PODCAST_COPY = PROJECT / ".local" / "end14" / "vault" / "播客"
TARGET = {"kind": "doc", "id": "stage14-podcast"}
TITLE = "第 14 阶段播客样例"
SYNTHETIC_BODY = "合成播客第一段\n\n合成播客第二段"
VIDEO = "abcdefghijk"
QUOTA = 8


def paragraphs(body):
    return [p.strip() for p in re.split(r"\n[ \t]*\n+", body) if p.strip()]


def podcast_excerpt(root):
    # Only read an excerpt from the project copy. Do not follow linked directories or files.
    sample = next((root / "a16z Podcast" / "speech").glob("20261211_The Two Things*.md"), None)
    if not sample or sample.resolve() != sample or not sample.is_file():
        raise AssertionError("缺少隔离播客样本或路径包含链接")
    with sample.open(encoding="utf-8-sig") as source:
        blocks = paragraphs(source.read(65536))[:-1]
    usable = [block for block in blocks if 30 <= len(block) <= 2000 and not block.startswith(("#", "---"))]
    if len(usable) < 2:
        raise AssertionError("样本缺少可对照的段落")
    return "\n\n".join(usable[:2])


class Stage14Parity:
    serve = test_membership_service.MembershipService.serve
    post = test_membership_service.MembershipService.post

    def setUp(self):
        scratch = PROJECT / ".local"
        scratch.mkdir(exist_ok=True)
        self.assertFalse(scratch.is_symlink(), "test scratch must remain in the project")
        root = Path(self.enterContext(tempfile.TemporaryDirectory(dir=scratch)))
        self.owner = secrets.token_urlsafe(32)
        # Enable task capability checks without a worker or a subscription scheduler.
        space = Workspace(root / "stage14.sqlite", self.mode, owner=self.owner, enabled=True, quota=QUOTA)
        self.server = self.enterContext(self.serve(space))
        self.member = self.join("member")
        self.guest = self.join("guest")
        pairing = self.call("pair", self.member["token"])
        self.device = self.call("redeem", pairing["pairing"], label="14C 设备")

    def call(self, operation, token=None, **data):
        status, result = self.post(self.server, operation, self.owner if token is None else token, **data)
        self.assertEqual(status, 200, operation)
        return result

    def reject(self, operation, token, status, error, **data):
        actual, result = self.post(self.server, operation, token, **data)
        self.assertEqual(actual, status, operation)
        self.assertTrue(result == {"error": error}, f"{operation} denial returned unexpected fields")

    def join(self, role):
        invite = self.call("invite", role=role)
        return self.call("join", invite["invitation"])

    def publish_sample(self):
        body = podcast_excerpt(PODCAST_COPY) if os.environ.get("SPARK_STAGE14_COPY") == "1" else SYNTHETIC_BODY
        payload = b"synthetic attachment"
        attachment = dict(name="sample.txt", data=base64.b64encode(payload).decode(),
                          sha256=hashlib.sha256(payload).hexdigest())
        doc = self.call("put", id=TARGET["id"], title=TITLE, body=body,
                        base=0, request="stage14-podcast", attachments=[attachment])
        grant = self.call("share", id=doc["id"], rev=doc["rev"], scope="member",
                          members=[self.member["id"], self.guest["id"]])
        return body, attachment, grant["rev"]

    def test_primary_and_device_match_v1_fields_and_share_personal_annotations(self):
        body, attachment, revision = self.publish_sample()
        member, device = self.member["token"], self.device["token"]
        primary_info = self.call("capabilities", member)
        self.assertIs(primary_info["accountSelfService"], self.mode == "cloud")
        self.assertIs(primary_info["documentImport"], True)
        self.assertEqual(self.call("capabilities", device), {
            **primary_info, "documentImport": False, "publicationHistory": False, "publicSources": False, "publicMarks": False, "publicationPictures": False, "publicationLayout": False, "accountSelfService": False, "memberStorage": False, "paired": True, "subscriptionSources": False, "subscriptionAutomation": False,
            "investment": dict(version=1, projects=False, outlook=False, renewal=False, funding=False, analysis=False, review=False, excerpts=False, categories=False, competition=False, participants=False, tracking=False),
        })
        # Required fields in the existing Mac v1 Info and Document decoders.
        legacy_info = dict(version=1, service=self.mode, workspace=self.call("capabilities")["workspace"],
                           member=self.member["id"], role="member", paired=False, episode=True, remaining=QUOTA)
        self.assertEqual({key: primary_info[key] for key in legacy_info}, legacy_info)
        self.assertTrue(primary_info["subscriptionSources"])
        document = self.call("read", member, id=TARGET["id"])
        legacy_doc = dict(id=TARGET["id"], owner="owner", title=TITLE, rev=revision, body=body, archived=False)
        self.assertTrue({key: document[key] for key in legacy_doc} == legacy_doc, "legacy read fields differ")
        self.assertEqual(document["attachments"], [attachment])
        self.assertTrue(self.call("read", device, id=TARGET["id"]) == document, "device read fields differ")
        for token in (member, device):
            self.assertEqual(self.call("versions", token, ids=[TARGET["id"]]), {TARGET["id"]: revision})
        self.assertEqual(self.call("shelf", member), self.call("shelf", device))
        row, = self.call("shelf", device)["items"]
        metadata = {**TARGET, "title": TITLE, "rev": revision, "updated": row["updated"]}
        self.assertEqual({key: row[key] for key in metadata}, metadata)
        self.assertIs(type(row["updated"]), int)
        primary = self.call("reader", member, **TARGET)
        self.assertTrue(primary == self.call("reader", device, **TARGET), "reader fields differ")
        expected = {**metadata, "body": body, "summary": "", "section": "body",
                    "paragraph": 0, "marks": [], "version": 0}
        self.assertTrue({key: primary[key] for key in expected} == expected, "reader wire projection differs")
        self.assertNotIn("attachments", primary)

        mark_from_main = reading_change(primary, 1, [mark(1, "主会话批注")])
        self.assertEqual(self.call("reading_save", member, **mark_from_main), {"version": 1})
        opened_on_device = self.call("reader", device, **TARGET)
        self.assertTrue(opened_on_device == {**primary, "paragraph": 1, "marks": mark_from_main["marks"],
                                            "version": 1}, "device did not receive primary reading state")
        mark_from_device = reading_change(opened_on_device, 0, [mark(1, "设备补注")])
        self.assertEqual(self.call("reading_save", device, **mark_from_device), {"version": 2})
        self.reject("reading_save", member, 409, "revision_conflict", **mark_from_main)
        self.assertTrue(self.call("reader", member, **TARGET) ==
                        {**primary, "marks": mark_from_device["marks"], "version": 2},
                        "primary did not receive device reading state")
        for token in (self.owner, self.guest["token"]):
            self.assertEqual(self.call("reader", token, **TARGET)["marks"], [])

    def test_review_reference_source_is_rechecked_after_share_withdrawal(self):
        body, _, revision = self.publish_sample()
        member, device, guest = self.member["token"], self.device["token"], self.guest["token"]
        original = self.call("reader", member, **TARGET)
        # The Web citation pins source kind, id, revision, section and index plus the excerpt text.
        section, index = "body", 1
        for token in (member, device, guest):
            opened = self.call("reader", token, **TARGET)
            self.assertEqual({key: opened[key] for key in (*TARGET, "rev")}, {**TARGET, "rev": revision})
            self.assertTrue(paragraphs(opened[section])[index] == paragraphs(body)[index], "citation text differs")

        self.call("share", id=TARGET["id"], rev=revision, scope="private")
        for token in (member, device, guest):
            self.reject("reader", token, 404, "not_found", **TARGET)
            self.reject("read", token, 404, "not_found", id=TARGET["id"])
            self.reject("reading_save", token, 404, "not_found", **reading_change(original, index))
            self.assertEqual(self.call("shelf", token)["items"], [])
            self.assertEqual(self.call("versions", token, ids=[TARGET["id"]]), {})
        still_visible = self.call("reader", **TARGET)
        self.assertGreater(still_visible["rev"], revision)
        self.assertTrue(still_visible["body"] == body, "withdrawing access changed the source text")

    def test_unpair_then_revoke_member_invalidates_cached_reference_and_workbench(self):
        self.publish_sample()
        member, device = self.member["token"], self.device["token"]
        draft = reading_change(self.call("reader", device, **TARGET))
        self.assertEqual(self.call("unpair", member, id=self.device["id"]), {"revoked": True})
        self.reject("reader", device, 403, "access_denied", **TARGET)
        self.reject("reading_save", device, 403, "access_denied", **draft)
        self.call("reader", member, **TARGET)
        self.call("subscription_inbox", member)

        pairing = self.call("pair", member)
        replacement = self.call("redeem", pairing["pairing"], label="14C 重配设备")["token"]
        self.call("reader", replacement, **TARGET)
        self.assertEqual(self.call("revoke", id=self.member["id"]), {"revoked": True})
        for token in (member, replacement):
            for operation in ("capabilities", "shelf", "subscription_inbox", "jobs"):
                self.reject(operation, token, 403, "access_denied")
            self.reject("reader", token, 403, "access_denied", **TARGET)
            self.reject("reading_save", token, 403, "access_denied", **draft)
        self.call("reader", self.guest["token"], **TARGET)

    def test_workbench_plan_confirmation_is_private_and_does_not_start_tasks(self):
        member, device, guest = self.member["token"], self.device["token"], self.guest["token"]
        source = self.call("subscription_save", member, kind="podcast", name=TITLE,
                           url="https://feeds.example.invalid/stage14")
        feed = dict(url=f"https://www.youtube.com/watch?v={VIDEO}", title=TITLE, guid="stage14",
                    published=datetime.now(timezone.utc).isoformat())
        with patch("packages.foundation.subscription_flow.fetch.discover", return_value=[feed]):
            inbox = self.call("subscription_check", member, ids=[source["id"]])
        self.assertEqual([row["id"] for row in inbox["sources"]], [source["id"]])
        item, = inbox["items"]
        self.assertEqual(item["source"], source["id"])
        other_inbox = self.call("subscription_inbox")
        self.assertEqual((other_inbox["sources"], other_inbox["items"]), ([], []))

        payload = dict(version=inbox["version"], selected=[item["id"]], ignore=[], restore=[], allowAudio=False)
        for token in (guest, device):
            self.assertFalse(self.call("capabilities", token)["subscriptionSources"])
            self.reject("subscription_inbox", token, 403, "access_denied")
            self.reject("subscription_plan", token, 403, "access_denied", **payload)
        plan = self.call("subscription_plan", member, **payload)
        self.assertEqual((plan["service"], plan["count"], plan["expectedCalls"], plan["remaining"]),
                         (self.mode, 1, 1, QUOTA))
        self.assertIs(plan["allowAudio"], False)
        key = {"plan": plan["plan"]}
        self.reject("subscription_start", member, 409, "confirmation_required", **key)
        for operation in ("subscription_confirm", "subscription_start"):
            self.reject(operation, self.owner, 404, "plan_not_found", **key)
            for token in (guest, device):
                self.reject(operation, token, 403, "access_denied", **key)
        self.assertEqual(self.call("subscription_confirm", member, **key), key)
        self.assertEqual(self.call("jobs", member), {"items": []})
        self.assertEqual(self.call("jobs", device), {"items": []})
        self.assertEqual(self.call("capabilities", member)["remaining"], QUOTA)


class TeamStage14Parity(Stage14Parity, unittest.TestCase):
    mode = "team"


class CloudStage14Parity(Stage14Parity, unittest.TestCase):
    mode = "cloud"
