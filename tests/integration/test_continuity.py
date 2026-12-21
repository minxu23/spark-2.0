"""Stage 16 minimal continuity loop HTTP integration tests for Team and Cloud."""

import secrets
import tempfile
import time
import unittest
from pathlib import Path
from unittest.mock import patch

import test_membership_service
from test_reader import mark, reading_change
from packages.foundation.workspace import Problem, Workspace

PROJECT = Path(__file__).resolve().parents[2]
DOC_ID = "cont-doc"
DOC_TITLE = "连续体验测试文档"
DOC_BODY = "第一段合成正文\n\n第二段合成正文"
VIDEO = "abcdefghijk"
QUOTA = 8


class ContinuityCases:
    serve = test_membership_service.MembershipService.serve
    post = test_membership_service.MembershipService.post

    def setUp(self):
        scratch = PROJECT / ".local"
        scratch.mkdir(exist_ok=True)
        self.root = Path(self.enterContext(tempfile.TemporaryDirectory(dir=scratch)))
        self.owner = secrets.token_urlsafe(32)
        self.space = Workspace(self.root / "continuity.sqlite", self.mode, owner=self.owner, enabled=True, quota=QUOTA)
        self.server = self.enterContext(self.serve(self.space))
        self.member = self.join("member")
        self.other = self.join("member")
        self.guest = self.join("guest")
        pairing = self.call("pair", self.member["token"])
        self.device = self.call("redeem", pairing["pairing"], label="iPhone")

    def call(self, operation, token=None, **data):
        status, result = self.post(self.server, operation, self.owner if token is None else token, **data)
        self.assertEqual(status, 200, (operation, result))
        return result

    def reject(self, operation, token, status, error, **data):
        actual, result = self.post(self.server, operation, token, **data)
        self.assertEqual(actual, status, (operation, result))
        self.assertEqual(result, {"error": error}, (operation, result))

    def join(self, role):
        invite = self.call("invite", role=role)
        return self.call("join", invite["invitation"])

    def create_doc(self, doc_id=DOC_ID, token=None, title=DOC_TITLE, body=DOC_BODY, base=0, request=None):
        return self.call(
            "put",
            token,
            id=doc_id,
            title=title,
            body=body,
            base=base,
            request=request or f"req-{doc_id}-{base}",
        )

    def test_capabilities_and_role_matrix(self):
        expected = {
            "version": 1,
            "recent": True,
            "personal": True,
            "exactMarks": False,
            "review": True,
            "handoff": True,
        }
        owner_caps = self.call("capabilities")["continuity"]
        member_caps = self.call("capabilities", self.member["token"])["continuity"]
        device_caps = self.call("capabilities", self.device["token"])["continuity"]
        self.assertEqual(owner_caps, expected)
        self.assertEqual(member_caps, expected)
        self.assertEqual(device_caps, expected)

        disabled = {
            "version": 1,
            "recent": False,
            "personal": False,
            "exactMarks": False,
            "review": False,
            "handoff": False,
        }
        self.assertEqual(self.call("capabilities", self.guest["token"])["continuity"], disabled)
        for op, payload in (
            ("continuity_list", {"type": "reading"}),
            ("personal_get", {"target": {"kind": "preferences"}}),
            ("personal_patch", {"target": {"kind": "preferences"}, "baseVersion": 0, "request": "g1", "set": {"appearance": {"theme": "green"}}}),
            ("handoff_issue", {"type": "reading", "target": {"kind": "doc", "id": "x"}, "stateVersion": 0, "sourceRev": 1}),
            ("handoff_resolve", {"ref": "missing"}),
        ):
            self.reject(op, self.guest["token"], 403, "read_only", **payload)

        if self.mode == "cloud":
            self.call("account_delete_request", self.other["token"], primaryToken=self.other["token"], confirm=True)
            self.assertEqual(self.call("capabilities", self.other["token"])["continuity"], disabled)
            self.reject("continuity_list", self.other["token"], 403, "account_pending", type="reading")
            with patch("time.time", return_value=int(time.time()) + 31 * 86400):
                self.assertEqual(self.call("capabilities", self.other["token"])["continuity"], disabled)
                self.reject("continuity_list", self.other["token"], 403, "account_frozen", type="reading")

    def test_owner_and_shared_fields(self):
        doc = self.create_doc(token=self.member["token"])
        self.assertEqual(self.call("read", self.member["token"], id=DOC_ID)["shared"], False)
        reader_view = self.call("reader", self.member["token"], kind="doc", id=DOC_ID)
        self.assertEqual(reader_view["owner"], self.member["id"])
        self.assertEqual(reader_view["shared"], False)

        # Grant to another member
        shared = self.call("share", self.member["token"], id=DOC_ID, rev=doc["rev"], scope="member", member=self.other["id"])
        self.assertEqual(self.call("read", self.member["token"], id=DOC_ID)["shared"], True)
        self.assertEqual(self.call("reader", self.member["token"], kind="doc", id=DOC_ID)["shared"], True)
        recipient_reader = self.call("reader", self.other["token"], kind="doc", id=DOC_ID)
        self.assertEqual(recipient_reader["owner"], self.member["id"])
        self.assertEqual(recipient_reader["shared"], True)
        self.assertEqual(self.call("read", self.other["token"], id=DOC_ID)["shared"], True)

        # Team scope on team mode
        if self.mode == "team":
            rev_team = self.call("share", self.member["token"], id=DOC_ID, rev=shared["rev"], scope="team")["rev"]
            self.assertEqual(self.call("reader", self.member["token"], kind="doc", id=DOC_ID)["shared"], True)
            shared_rev = rev_team
        else:
            shared_rev = shared["rev"]

        # Editing from paired device makes the new revision private again
        self.create_doc(token=self.device["token"], body="更新后的正文", base=shared_rev, request="edit-priv")
        self.assertEqual(self.call("read", self.member["token"], id=DOC_ID)["shared"], False)
        self.assertEqual(self.call("reader", self.member["token"], kind="doc", id=DOC_ID)["shared"], False)

    def test_continuity_list_reading_task_pagination_and_isolation(self):
        member, device, other = self.member["token"], self.device["token"], self.other["token"]
        doc1 = self.create_doc("d1", token=member, title="文档一")
        doc2 = self.create_doc("d2", token=member, title="文档二")
        doc3 = self.create_doc("d3", token=member, title="文档三")

        with patch("time.time", return_value=1700000100):
            r1 = self.call("reader", member, kind="doc", id="d1")
            s1 = self.call("reading_save", member, **reading_change(r1, 0, [mark(0, "笔记一")]))
        with patch("time.time", return_value=1700000200):
            r2 = self.call("reader", device, kind="doc", id="d2")
            s2 = self.call("reading_save", device, **reading_change(r2, 1))
        with patch("time.time", return_value=1700000300):
            r3 = self.call("reader", member, kind="doc", id="d3")
            s3 = self.call("reading_save", member, **reading_change(r3, 0))

        # Re-saving d1 moves it to the top without creating duplicates
        with patch("time.time", return_value=1700000400):
            r1_again = self.call("reader", device, kind="doc", id="d1")
            s1_again = self.call("reading_save", device, **reading_change(r1_again, 1, [mark(0, "笔记一")]))

        first = self.call("continuity_list", member, type="reading", limit=2)
        self.assertEqual([x["target"]["id"] for x in first["items"]], ["d1", "d3"])
        self.assertEqual(first["items"][0]["deviceLabel"], "iPhone")
        self.assertEqual(first["items"][0]["stateVersion"], s1_again["version"])
        self.assertEqual(first["items"][0]["sourceRev"], doc1["rev"])
        self.assertEqual(first["items"][0]["title"], "文档一")
        self.assertEqual(first["items"][0]["confirmedAt"], 1700000400)
        self.assertEqual(first["items"][1]["stateVersion"], s3["version"])
        self.assertNotIn("deviceLabel", first["items"][1])
        self.assertIsNotNone(first["next"])

        second = self.call("continuity_list", member, type="reading", limit=2, after=first["next"])
        self.assertEqual([x["target"]["id"] for x in second["items"]], ["d2"])
        self.assertEqual(second["items"][0]["stateVersion"], s2["version"])
        self.assertIsNone(second["next"])

        # Other member cannot see member's activities
        self.assertEqual(self.call("continuity_list", other, type="reading"), {"items": [], "next": None})
        # No review sessions saved yet
        self.assertEqual(self.call("continuity_list", member, type="review"), {"items": [], "next": None})

        # Archiving removes d1 from list
        self.call("archive", member, id="d1", rev=doc1["rev"])
        after_archive = self.call("continuity_list", member, type="reading", limit=10)
        self.assertEqual([x["target"]["id"] for x in after_archive["items"]], ["d3", "d2"])

        # Revoking share removes doc from recipient's reading activities
        self.call("share", member, id="d2", rev=doc2["rev"], scope="member", member=self.other["id"])
        ro = self.call("reader", other, kind="doc", id="d2")
        self.call("reading_save", other, **reading_change(ro, 0))
        self.assertEqual([x["target"]["id"] for x in self.call("continuity_list", other, type="reading")["items"]], ["d2"])
        self.call("share", member, id="d2", rev=doc2["rev"] + 1, scope="private")
        self.assertEqual(self.call("continuity_list", other, type="reading")["items"], [])

        # Task activities on submit, pause, resume, cancel
        job = self.call("submit", member, video=VIDEO, allowAudio=False, request="task-req-1")
        tasks_list = self.call("continuity_list", device, type="task")
        self.assertEqual(len(tasks_list["items"]), 1)
        self.assertEqual(tasks_list["items"][0]["target"], {"kind": "job", "id": job["id"]})
        self.assertEqual(tasks_list["items"][0]["stateVersion"], job["revision"])

        paused = self.call("pause", device, id=job["id"])
        self.assertGreater(paused["revision"], job["revision"])
        tasks_after = self.call("continuity_list", member, type="task")
        self.assertEqual(tasks_after["items"][0]["stateVersion"], paused["revision"])
        self.assertEqual(tasks_after["items"][0]["deviceLabel"], "iPhone")

        resumed = self.call("resume", member, id=job["id"])
        cancelled = self.call("cancel", member, id=job["id"])
        self.assertEqual(self.call("continuity_list", member, type="task")["items"][0]["stateVersion"], cancelled["revision"])
        self.assertGreater(cancelled["revision"], resumed["revision"])
        self.assertEqual(self.call("continuity_list", other, type="task")["items"], [])

    def test_personal_get_and_patch(self):
        member, device, other = self.member["token"], self.device["token"], self.other["token"]
        # Preferences initial state
        prefs = self.call("personal_get", member, target={"kind": "preferences"})
        self.assertEqual(prefs, {"version": 0, "fields": {}})

        # Preferences merge and single-key removal
        p1 = self.call(
            "personal_patch",
            member,
            target={"kind": "preferences"},
            baseVersion=0,
            request="pref-1",
            set={"appearance": {"theme": "green", "language": "zh"}},
        )
        self.assertEqual(p1["version"], 1)
        # Idempotent replay
        self.assertEqual(
            self.call(
                "personal_patch",
                member,
                target={"kind": "preferences"},
                baseVersion=0,
                request="pref-1",
                set={"appearance": {"theme": "green", "language": "zh"}},
            ),
            p1,
        )
        # Changed payload with same request
        self.reject(
            "personal_patch",
            member,
            409,
            "request_changed",
            target={"kind": "preferences"},
            baseVersion=0,
            request="pref-1",
            set={"appearance": {"theme": "blue"}},
        )
        p2 = self.call(
            "personal_patch",
            device,
            target={"kind": "preferences"},
            baseVersion=1,
            request="pref-2",
            set={"appearance": {"titleFont": "kai"}},
            remove=["appearance.theme"],
        )
        self.assertEqual(p2["version"], 2)
        self.assertEqual(
            self.call("personal_get", member, target={"kind": "preferences"})["fields"],
            {"appearance": {"language": "zh", "titleFont": "kai"}},
        )
        # Preferences reject sourceRev and resource fields
        self.reject(
            "personal_patch",
            member,
            400,
            "invalid_request",
            target={"kind": "preferences"},
            sourceRev=0,
            baseVersion=2,
            request="pref-bad-rev",
            set={"appearance": {"theme": "blue"}},
        )
        self.reject(
            "personal_patch",
            member,
            400,
            "invalid_request",
            target={"kind": "preferences"},
            baseVersion=2,
            request="pref-bad-field",
            set={"starred": True},
        )

        # Resource target
        doc = self.create_doc(token=member)
        r0 = self.call("reader", member, kind="doc", id=DOC_ID)
        rs0 = self.call("reading_save", member, **reading_change(r0, 1, [mark(0, "保留批注")]))
        init = self.call("personal_get", member, target={"kind": "doc", "id": DOC_ID})
        self.assertEqual(init, {"version": 0, "sourceRev": doc["rev"], "fields": {}})

        # Patch appearance on doc rejected; marksByID rejected as capability_disabled
        self.reject(
            "personal_patch",
            member,
            400,
            "invalid_request",
            target={"kind": "doc", "id": DOC_ID},
            sourceRev=doc["rev"],
            baseVersion=0,
            request="doc-bad-app",
            set={"appearance": {"theme": "green"}},
        )
        self.reject(
            "personal_patch",
            member,
            403,
            "capability_disabled",
            target={"kind": "doc", "id": DOC_ID},
            sourceRev=doc["rev"],
            baseVersion=0,
            request="doc-marks",
            set={"marksByID": {"m1": {}}},
        )

        # Set/remove conflict
        self.reject(
            "personal_patch",
            member,
            400,
            "invalid_request",
            target={"kind": "doc", "id": DOC_ID},
            sourceRev=doc["rev"],
            baseVersion=0,
            request="doc-conflict-sr",
            set={"starred": True},
            remove=["starred"],
        )

        s1 = self.call(
            "personal_patch",
            member,
            target={"kind": "doc", "id": DOC_ID},
            sourceRev=doc["rev"],
            baseVersion=0,
            request="doc-p1",
            set={
                "read": True,
                "starred": True,
                "later": False,
                "tags": ["AI", "投资"],
                "remark": "重点重读",
                "positions": {"summary": {"rev": doc["rev"], "section": "summary", "paragraph": 0}, "body": {"rev": doc["rev"], "section": "body", "paragraph": 1}},
            },
        )
        self.assertEqual(s1["version"], 1)

        # Base version and sourceRev conflicts
        self.reject(
            "personal_patch",
            member,
            409,
            "revision_conflict",
            target={"kind": "doc", "id": DOC_ID},
            sourceRev=doc["rev"],
            baseVersion=0,
            request="doc-stale-base",
            set={"starred": False},
        )
        self.reject(
            "personal_patch",
            member,
            409,
            "revision_conflict",
            target={"kind": "doc", "id": DOC_ID},
            sourceRev=doc["rev"] + 99,
            baseVersion=1,
            request="doc-stale-rev",
            set={"starred": False},
        )

        # Nested position remove leaves other edition intact
        s2 = self.call(
            "personal_patch",
            device,
            target={"kind": "doc", "id": DOC_ID},
            sourceRev=doc["rev"],
            baseVersion=1,
            request="doc-p2",
            remove=["positions.summary"],
        )
        self.assertEqual(s2["version"], 2)
        state = self.call("personal_get", member, target={"kind": "doc", "id": DOC_ID})
        self.assertEqual(state["fields"]["positions"], {"body": {"rev": doc["rev"], "section": "body", "paragraph": 1}})
        self.assertEqual(state["fields"]["tags"], ["AI", "投资"])

        # Does not touch reading_save version or marks
        after_reader = self.call("reader", member, kind="doc", id=DOC_ID)
        self.assertEqual(after_reader["version"], rs0["version"])
        self.assertEqual(after_reader["marks"], [mark(0, "保留批注")])

        # Unauthorized member gets 404
        self.reject("personal_get", other, 404, "not_found", target={"kind": "doc", "id": DOC_ID})
        self.reject(
            "personal_patch",
            other,
            404,
            "not_found",
            target={"kind": "doc", "id": DOC_ID},
            sourceRev=doc["rev"],
            baseVersion=0,
            request="other-p1",
            set={"starred": True},
        )

    def test_handoff_issue_and_resolve(self):
        member, device, other = self.member["token"], self.device["token"], self.other["token"]
        doc = self.create_doc(token=member)
        r = self.call("reader", member, kind="doc", id=DOC_ID)
        saved = self.call("reading_save", member, **reading_change(r, 1))
        workspace_id = self.call("capabilities")["workspace"]

        # A document cannot stand in for a session
        self.reject(
            "handoff_issue",
            member,
            400,
            "invalid_request",
            type="review",
            target={"kind": "doc", "id": DOC_ID},
            stateVersion=0,
        )
        # Stale stateVersion / sourceRev rejected
        self.reject(
            "handoff_issue",
            member,
            409,
            "revision_conflict",
            type="reading",
            target={"kind": "doc", "id": DOC_ID},
            stateVersion=0,
            sourceRev=doc["rev"],
        )
        self.reject(
            "handoff_issue",
            member,
            409,
            "revision_conflict",
            type="reading",
            target={"kind": "doc", "id": DOC_ID},
            stateVersion=saved["version"],
            sourceRev=doc["rev"] + 1,
        )

        # Valid reading handoff
        base_now = int(time.time())
        with patch("time.time", return_value=base_now):
            issued = self.call(
                "handoff_issue",
                member,
                type="reading",
                target={"kind": "doc", "id": DOC_ID},
                stateVersion=saved["version"],
                sourceRev=doc["rev"],
            )
        self.assertEqual(set(issued), {"workspace", "ref", "expires"})
        self.assertEqual(issued["workspace"], workspace_id)
        self.assertEqual(issued["expires"], base_now + 300)

        # Paired device resolves repeatedly without extending expires
        with patch("time.time", return_value=base_now + 60):
            resolved1 = self.call("handoff_resolve", device, ref=issued["ref"])
            resolved2 = self.call("handoff_resolve", device, ref=issued["ref"])
        expected = {
            "type": "reading",
            "target": {"kind": "doc", "id": DOC_ID},
            "stateVersion": saved["version"],
            "sourceRev": doc["rev"],
            "expires": base_now + 300,
        }
        self.assertEqual(resolved1, expected)
        self.assertEqual(resolved2, expected)

        # Other member and expired ref both return 404 not_found
        with patch("time.time", return_value=base_now + 60):
            self.reject("handoff_resolve", other, 404, "not_found", ref=issued["ref"])
        with patch("time.time", return_value=base_now + 301):
            self.reject("handoff_resolve", device, 404, "not_found", ref=issued["ref"])

        # Task handoff
        job = self.call("submit", member, video=VIDEO, allowAudio=False, request="handoff-job-1")
        task_ref = self.call(
            "handoff_issue",
            member,
            type="task",
            target={"kind": "job", "id": job["id"]},
            stateVersion=job["revision"],
        )
        task_resolved = self.call("handoff_resolve", device, ref=task_ref["ref"])
        self.assertEqual(
            task_resolved,
            {
                "type": "task",
                "target": {"kind": "job", "id": job["id"]},
                "stateVersion": job["revision"],
                "expires": task_ref["expires"],
            },
        )

        # Archiving doc makes previously issued ref resolve to 404
        with patch("time.time", return_value=base_now + 10):
            fresh = self.call(
                "handoff_issue",
                member,
                type="reading",
                target={"kind": "doc", "id": DOC_ID},
                stateVersion=saved["version"],
                sourceRev=doc["rev"],
            )
            self.call("archive", member, id=DOC_ID, rev=doc["rev"])
            self.reject("handoff_resolve", device, 404, "not_found", ref=fresh["ref"])

        # Unpairing device returns 403 access_denied
        self.call("unpair", member, id=self.device["id"])
        self.reject("handoff_resolve", device, 403, "access_denied", ref=task_ref["ref"])


class TeamContinuityTests(ContinuityCases, unittest.TestCase):
    mode = "team"


class CloudContinuityTests(ContinuityCases, unittest.TestCase):
    mode = "cloud"


class LocalContinuityTests(unittest.TestCase):
    def test_local_mode_disables_continuity(self):
        scratch = PROJECT / ".local"
        scratch.mkdir(exist_ok=True)
        with tempfile.TemporaryDirectory(dir=scratch) as tmp:
            token = secrets.token_urlsafe(32)
            space = Workspace(Path(tmp) / "local.sqlite", "local", owner=token)
            caps = space.call("capabilities", token, {})
            self.assertEqual(
                caps["continuity"],
                {
                    "version": 1,
                    "recent": False,
                    "personal": False,
                    "exactMarks": False,
                    "review": False,
                    "handoff": False,
                },
            )
            with self.assertRaises(Problem) as ctx:
                space.call("continuity_list", token, {"type": "reading"})
            self.assertEqual((ctx.exception.code, ctx.exception.reason), (403, "local_only"))


if __name__ == "__main__":
    unittest.main()
