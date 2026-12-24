"""G4 acceptance over /v1 in isolated Team and Cloud service modes."""

import base64
import hashlib
import secrets
import tempfile
import unittest
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
from threading import Barrier
from types import SimpleNamespace
from unittest.mock import patch

import test_membership_service
from packages.foundation import workspace


DOC = {"kind": "doc", "id": "g4-source"}
SESSION = {"kind": "session", "id": "g4-review"}
QUOTE = "第二段合成原文。"
BODY = "第一段合成原文。\n\n" + QUOTE
TITLE = "G4 合成资料"
MARKS = [{"section": "body", "paragraph": 0, "note": "合成批注"}]
RAW = b"G4 synthetic attachment"
ATTACHMENT = dict(name="fixture.txt", data=base64.b64encode(RAW).decode("ascii"),
                  sha256=hashlib.sha256(RAW).hexdigest())
EMPTY = {"items": [], "next": None}
NOT_FOUND = (404, {"error": "not_found"})
CONFLICT = (409, {"error": "revision_conflict"})
CHANGED = (409, {"error": "request_changed"})
DENIED = (403, {"error": "access_denied"})
NOT_OWNER = (403, {"error": "not_owner"})


class Stage17G4:
    serve = test_membership_service.MembershipService.serve
    post = test_membership_service.MembershipService.post

    def setUp(self):
        self.now = 1_800_000_000
        self.enterContext(patch.object(workspace, "time", SimpleNamespace(time=lambda: self.now)))
        root = Path(self.enterContext(tempfile.TemporaryDirectory(prefix=f"spark-g4-{self.mode}-")))
        self.admin = secrets.token_urlsafe(32)
        self.space = workspace.Workspace(root / "g4.sqlite", self.mode, owner=self.admin, quota=8)
        self.server = self.enterContext(self.serve(self.space))
        self.author = self.join()
        self.recipient = self.join()
        self.main = self.author["token"]
        self.phone = self.pair(self.author, "G4 phone")
        self.tablet = self.pair(self.author, "G4 tablet")
        self.reader = self.pair(self.recipient, "G4 shared reader")
        self.recipient_sessions = (self.recipient["token"], self.reader)
        self.assertEqual(len({self.main, self.phone, self.tablet, *self.recipient_sessions}), 5)
        self.rev = self.ok("put", self.main, **self.edit(0, "g4-create", attachments=[ATTACHMENT]))["rev"]
        self.assertEqual(self.rev, 1)

    def tearDown(self):
        for token in (self.main, self.phone, self.tablet):
            self.assertEqual(self.ok("capabilities", token)["remaining"], 8)
        self.assertEqual(self.ok("jobs", self.main)["items"], [])

    def send(self, operation, token, **payload):
        return self.post(self.server, operation, token, **payload)

    def ok(self, operation, token, **payload):
        status, result = self.send(operation, token, **payload)
        self.assertEqual(status, 200, (operation, result))
        return result

    def join(self):
        invite = self.ok("invite", self.admin, role="member")
        return self.ok("join", invite["invitation"])

    def pair(self, member, label):
        ticket = self.ok("pair", member["token"])
        device = self.ok("redeem", ticket["pairing"], label=label)["token"]
        caps = self.ok("capabilities", device)
        self.assertEqual((caps["service"], caps["version"], caps["member"], caps["role"], caps["paired"]),
                         (self.mode, 1, member["id"], "member", True))
        return device

    def edit(self, base, request, body=BODY, **changes):
        return dict(id=DOC["id"], title=TITLE, body=body, base=base, request=request, **changes)

    def read(self, token):
        return self.ok("read", token, id=DOC["id"])

    def grant(self, rev):
        return self.ok("share", self.main, id=DOC["id"], rev=rev, scope="member",
                       member=self.recipient["id"])["rev"]

    def assert_hidden(self, token):
        self.assertEqual(self.send("reader", token, **DOC), NOT_FOUND)
        self.assertEqual(self.send("read", token, id=DOC["id"]), NOT_FOUND)
        self.assertEqual(self.ok("versions", token, ids=[DOC["id"]]), {})
        for operation in ("shelf", "search", "pull"):
            self.assertEqual(self.ok(operation, token), EMPTY, operation)

    def compete(self, operation, left, right):
        # Both independent HTTP handlers must reach the write entry point before
        # either can acquire the real SQLite transaction.
        ready = Barrier(2, timeout=2)
        call = self.space.call

        def start(op, token, payload):
            if op == operation:
                ready.wait()
            return call(op, token, payload)

        with patch.object(self.space, "call", new=start), ThreadPoolExecutor(max_workers=2) as pool:
            requests = [(self.phone, left), (self.tablet, right)]
            pending = [pool.submit(self.send, operation, token, **payload) for token, payload in requests]
            responses = [future.result(timeout=5) for future in pending]
        self.assertCountEqual([status for status, _ in responses], [200, 409], operation)
        index = 0 if responses[0][0] == 200 else 1
        self.assertEqual(responses[1 - index], CONFLICT, operation)
        return responses[index][1], requests[index][1], requests[1 - index][1]

    def test_reading_race_keeps_marks_and_content_revision(self):
        initial = dict(DOC, rev=self.rev, version=0, section="body", paragraph=0, marks=MARKS)
        saved = self.ok("reading_save", self.main, **initial)
        scrolled = dict(initial, version=saved["version"], paragraph=1)
        annotated = dict(initial, version=saved["version"], marks=[dict(MARKS[0], note="另一份合成批注")])
        receipt, winner, loser = self.compete("reading_save", scrolled, annotated)
        self.assertEqual(receipt, {"version": saved["version"] + 1})
        self.assertEqual(self.send("reading_save", self.phone, **loser), CONFLICT)
        for token in (self.main, self.phone, self.tablet):
            state = self.ok("reader", token, **DOC)
            self.assertEqual((state["body"], state["rev"], state["version"], state["paragraph"], state["marks"]),
                             (BODY, self.rev, receipt["version"], winner["paragraph"], winner["marks"]))

        # A scroll-only retry after re-reading the winner must carry all current marks.
        head = self.ok("reader", self.tablet, **DOC)
        scroll = dict(initial, version=head["version"], paragraph=1, marks=head["marks"])
        confirmed = self.ok("reading_save", self.tablet, **scroll)
        head = self.ok("reader", self.phone, **DOC)
        self.assertEqual((head["version"], head["paragraph"], head["marks"]),
                         (confirmed["version"], 1, scroll["marks"]))
        self.assertEqual(self.read(self.main)["rev"], self.rev)

    def test_personal_position_race_and_stale_source(self):
        initial = dict(target=DOC, sourceRev=self.rev, baseVersion=0)
        left = dict(initial, request="g4-position-phone", set={"positions": {"body": {"paragraph": 0}}})
        right = dict(initial, request="g4-position-tablet", set={"positions": {"body": {"paragraph": 1}}})
        receipt, winner, loser = self.compete("personal_patch", left, right)
        position = dict(winner["set"]["positions"]["body"], rev=self.rev)
        self.assertEqual(receipt["version"], 1)
        self.assertEqual(self.ok("personal_patch", self.main, **winner), receipt)
        self.assertEqual(self.send("personal_patch", self.phone, **dict(loser, request=winner["request"])), CHANGED)
        expected = dict(version=1, sourceRev=self.rev, rev=self.rev, fields={"positions": {"body": position}})
        for token in (self.main, self.phone, self.tablet):
            self.assertEqual(self.ok("personal_get", token, target=DOC), expected)
            self.assertEqual(self.ok("reader", token, **DOC)["version"], 0)
            self.assertEqual(self.ok("continuity_list", token, type="reading"), EMPTY)

        self.ok("put", self.main, **self.edit(self.rev, "g4-position-new-edition", "插入新段。\n\n" + BODY))
        self.assertEqual(self.send("personal_patch", self.tablet, **dict(loser, baseVersion=1)), CONFLICT)
        self.assertEqual(self.ok("personal_get", self.phone, target=DOC)["fields"], {})

    def test_shared_document_race_attachments_archive_and_restore(self):
        rev = self.grant(self.rev)
        for token in self.recipient_sessions:
            received = self.read(token)
            self.assertEqual((received["rev"], received["body"], received["attachments"], received["shared"]),
                             (rev, BODY, [ATTACHMENT], True))
            self.assertEqual(self.send("put", token, **self.edit(rev, "g4-non-owner")), NOT_OWNER)
        self.assertEqual(self.send("share", self.phone, id=DOC["id"], rev=rev, scope="private"),
                         (403, {"error": "primary_only"}))

        left = self.edit(rev, "g4-put-phone", BODY + "\n\n手机编辑。")
        right = self.edit(rev, "g4-put-tablet", BODY + "\n\n平板编辑。")
        receipt, winner, loser = self.compete("put", left, right)
        self.assertEqual(receipt, {"id": DOC["id"], "rev": rev + 1})
        for token in self.recipient_sessions:
            self.assert_hidden(token)
            self.assertEqual(self.send("put", token, **loser), NOT_OWNER)
        current = self.read(self.tablet)
        self.assertEqual((current["rev"], current["body"], current["attachments"], current["shared"]),
                         (receipt["rev"], winner["body"], [ATTACHMENT], False))

        merged = self.edit(receipt["rev"], "g4-merge", winner["body"] + "\n\n" + loser["body"].split("\n\n")[-1])
        merged_rev = self.ok("put", self.phone, **merged)["rev"]
        self.assertEqual(merged_rev, receipt["rev"] + 1)
        self.assertEqual(self.ok("put", self.tablet, **winner), receipt)
        self.assertEqual(self.send("put", self.tablet, **dict(merged, request=winner["request"])), CHANGED)
        merged_read = self.read(self.main)
        self.assertEqual((merged_read["rev"], merged_read["body"], merged_read["attachments"]),
                         (merged_rev, merged["body"], [ATTACHMENT]))

        malformed = self.edit(merged_rev, "g4-malformed", merged["body"],
                              attachments=[ATTACHMENT, dict(ATTACHMENT, name="bad.txt", sha256="0" * 64)])
        self.assertEqual(self.send("put", self.phone, **malformed), (400, {"error": "checksum_mismatch"}))
        self.assertEqual(self.read(self.tablet), merged_read)
        cleared_rev = self.ok("put", self.phone,
                              **self.edit(merged_rev, "g4-clear", merged["body"], attachments=[]))["rev"]
        self.assertEqual(cleared_rev, merged_rev + 1)
        self.assertEqual(self.read(self.tablet)["attachments"], [])

        shared_rev = self.grant(cleared_rev)
        self.assertEqual(self.read(self.reader)["attachments"], [])
        self.assertEqual(self.send("archive", self.tablet, id=DOC["id"], rev=cleared_rev), CONFLICT)
        archived = self.ok("archive", self.tablet, id=DOC["id"], rev=shared_rev)
        self.assertEqual(archived, dict(id=DOC["id"], rev=shared_rev + 1, archived=True))
        self.assertEqual(self.send("restore", self.phone, id=DOC["id"], rev=shared_rev), CONFLICT)
        self.assertEqual(self.send("reader", self.phone, **DOC), NOT_FOUND)
        self.assertEqual(self.ok("versions", self.phone, ids=[DOC["id"]]), {})
        self.assertEqual(self.ok("shelf", self.phone), EMPTY)
        fallback = self.read(self.main)
        self.assertEqual((fallback["archived"], fallback["rev"], fallback["body"], fallback["attachments"]),
                         (True, archived["rev"], merged["body"], []))
        trash, = self.ok("pull", self.phone)["items"]
        self.assertEqual((trash["id"], trash["rev"], trash["archived"]), (DOC["id"], archived["rev"], True))
        for token in self.recipient_sessions:
            self.assert_hidden(token)
            self.assertEqual(self.send("restore", token, id=DOC["id"], rev=archived["rev"]), NOT_FOUND)

        restored = self.ok("restore", self.phone, id=DOC["id"], rev=archived["rev"])
        self.assertEqual(restored, dict(id=DOC["id"], rev=archived["rev"] + 1, archived=False))
        self.assertEqual(self.ok("reader", self.tablet, **DOC)["body"], merged["body"])
        self.assertEqual(self.read(self.main), dict(fallback, rev=restored["rev"], archived=False, shared=False))
        for token in self.recipient_sessions:
            self.assert_hidden(token)

    def review_payload(self, token):
        source = self.ok("reader", token, **DOC)
        anchor = dict(DOC, rev=source["rev"], section="body", paragraph=1, quote=QUOTE)
        return dict(target=SESSION, baseVersion=0, request="g4-review-create", sources=[anchor],
                    content=dict(title="G4 合成复盘", draft="合成草稿",
                                 messages=[dict(id="answer", role="assistant", text="合成复盘答复",
                                                sourceIndices=[0])]))

    def issue(self, token, version):
        issued = self.ok("handoff_issue", token, type="review", target=SESSION, stateVersion=version)
        self.assertEqual(set(issued), {"workspace", "ref", "expires"})
        self.assertEqual(issued["workspace"], self.ok("capabilities", token)["workspace"])
        self.assertEqual(issued["expires"], self.now + 300)
        return issued

    def resolve(self, token, issued, receipt):
        resolved = self.ok("handoff_resolve", token, ref=issued["ref"])
        self.assertEqual(resolved, dict(type="review", target=SESSION, stateVersion=receipt["version"],
                                        expires=issued["expires"]))
        return resolved

    def resume_recent(self, token, payload, receipt):
        activity, = self.ok("continuity_list", token, type="review")["items"]
        self.assertEqual((activity["type"], activity["target"], activity["stateVersion"], activity["confirmedAt"]),
                         ("review", SESSION, receipt["version"], receipt["confirmedAt"]))
        state = self.ok("review_get", token, target=activity["target"])
        self.assertEqual(state, dict(receipt, sources=payload["sources"], content=payload["content"]))
        anchor, = state["sources"]
        material = self.ok("reader", token, kind=anchor["kind"], id=anchor["id"])
        self.assertEqual((material["rev"], material[anchor["section"]].split("\n\n")[anchor["paragraph"]]),
                         (anchor["rev"], QUOTE))

    def seed_review(self, sessions):
        primary, paired = sessions
        payload = self.review_payload(primary)
        receipt = self.ok("review_save", paired, **payload)
        self.assertEqual(receipt, {"version": 1, "confirmedAt": self.now})
        issued = self.issue(primary, receipt["version"])
        late_route = self.resolve(paired, issued, receipt)
        for token in sessions:
            self.resume_recent(token, payload, receipt)
        return payload, receipt, issued, late_route

    def assert_review_hidden(self, token, issued, late_route, answer=NOT_FOUND):
        self.assertEqual(self.send("handoff_resolve", token, ref=issued["ref"]), NOT_FOUND)
        # Simulate delivery of an earlier routing callback after invalidation.
        # Its target must still pass a fresh authorized snapshot lookup.
        self.assertEqual(self.send("review_get", token, target=late_route["target"]), answer)
        self.assertEqual(self.ok("continuity_list", token, type="review"), EMPTY)

    def test_review_race_cross_device_recovery_and_old_version(self):
        initial, saved, old_ref, _ = self.seed_review((self.main, self.phone))
        left = dict(initial, baseVersion=saved["version"], request="g4-review-phone",
                    content=dict(initial["content"], draft="手机并发复盘草稿"))
        right = dict(initial, baseVersion=saved["version"], request="g4-review-tablet",
                     content=dict(initial["content"], draft="平板并发复盘草稿"))
        receipt, winner, loser = self.compete("review_save", left, right)
        self.assertEqual(receipt, {"version": saved["version"] + 1, "confirmedAt": self.now})
        self.assertEqual(self.send("review_save", self.tablet, **loser), CONFLICT)
        self.assertEqual(self.ok("review_save", self.main, **winner), receipt)
        self.assertEqual(self.send("review_save", self.phone, **dict(loser, request=winner["request"])), CHANGED)
        new_ref = self.issue(self.phone, receipt["version"])
        for token in (self.main, self.phone, self.tablet):
            self.assertEqual(self.send("handoff_resolve", token, ref=old_ref["ref"]), NOT_FOUND)
            self.resolve(token, new_ref, receipt)
            self.resume_recent(token, winner, receipt)

    def test_handoff_expiry_and_identity_switch_with_same_source_access(self):
        # Both members can read the same revision. Source access grants no access
        # to another member's review, activity list, or pending route.
        rev = self.grant(self.rev)
        payload, receipt, issued, late_route = self.seed_review((self.main, self.phone))
        for token in self.recipient_sessions:
            self.assertEqual(self.read(token)["rev"], rev)
            self.assert_review_hidden(token, issued, late_route)
        self.now = issued["expires"] - 1
        for token in (self.main, self.phone):
            self.resolve(token, issued, receipt)
        self.now += 1
        for token in (self.main, self.phone):
            self.assertEqual(self.send("handoff_resolve", token, ref=issued["ref"]), NOT_FOUND)
            self.resume_recent(token, payload, receipt)

    def test_review_delete_rejects_stale_queue_even_with_latest_version(self):
        payload, receipt, issued, late_route = self.seed_review((self.main, self.phone))
        deletion = dict(target=SESSION, baseVersion=receipt["version"], request="g4-delete")
        self.assertEqual(self.send("review_delete", self.tablet, **dict(deletion, baseVersion=0)), CONFLICT)
        deleted = self.ok("review_delete", self.tablet, **deletion)
        self.assertEqual(deleted, {"version": receipt["version"] + 1, "deleted": True})
        for token in (self.main, self.phone):
            self.assertEqual(self.ok("review_delete", token, **deletion), deleted)
            self.assertEqual(self.ok("review_save", token, **payload), receipt)
            for base in (0, receipt["version"], deleted["version"]):
                self.assertEqual(self.send("review_save", token, **dict(payload, baseVersion=base,
                                                                       request=f"g4-deleted-queue-{base}")),
                                 CONFLICT)
            self.assert_review_hidden(token, issued, late_route)

    def test_source_edit_invalidates_old_paragraph_even_when_quote_survives(self):
        payload, receipt, issued, late_route = self.seed_review((self.main, self.phone))
        body = "插入合成新段。\n\n" + BODY
        rev = self.ok("put", self.tablet, **self.edit(self.rev, "g4-new-edition", body))["rev"]
        self.assertEqual(rev, self.rev + 1)
        for token in (self.main, self.phone):
            self.assertEqual(self.ok("reader", token, **DOC)["body"], body)
            # The answer tells a changed text from a lost permission.
            self.assert_review_hidden(token, issued, late_route, (404, {"error": "not_found", "changed": True}))
            self.assertEqual(self.send("review_save", token, **dict(payload, baseVersion=receipt["version"],
                                                                   request="g4-old-anchor-queue")), CONFLICT)

    def test_share_withdrawal_rejects_old_route_and_offline_writes(self):
        rev = self.grant(self.rev)
        payload, receipt, issued, late_route = self.seed_review(self.recipient_sessions)
        reading = dict(DOC, rev=rev, version=0, section="body", paragraph=1, marks=MARKS)
        personal = dict(target=DOC, sourceRev=rev, baseVersion=0, request="g4-revoked-personal-queue",
                        set={"starred": True})
        private = self.ok("share", self.main, id=DOC["id"], rev=rev, scope="private")
        self.assertEqual(private["rev"], rev + 1)
        for token in self.recipient_sessions:
            # An exact retransmission may return the old receipt, which carries
            # no source bytes and cannot make the old route or activity valid.
            self.assertEqual(self.ok("review_save", token, **payload), receipt)
            self.assertEqual(self.send("review_save", token, **dict(payload, baseVersion=receipt["version"],
                                                                   request="g4-revoked-review-queue")), NOT_FOUND)
            self.assertEqual(self.send("reading_save", token, **reading), NOT_FOUND)
            self.assertEqual(self.send("personal_get", token, target=DOC), NOT_FOUND)
            self.assertEqual(self.send("personal_patch", token, **personal), NOT_FOUND)
            self.assertEqual(self.send("put", token, **self.edit(rev, "g4-revoked-doc-queue")), NOT_OWNER)
            self.assertEqual(self.send("handoff_issue", token, type="review", target=SESSION,
                                       stateVersion=receipt["version"]), NOT_FOUND)
            self.assert_review_hidden(token, issued, late_route)
            self.assert_hidden(token)
            self.assertEqual(self.ok("capabilities", token)["remaining"], 8)
        current = self.read(self.main)
        self.assertEqual((current["rev"], current["body"], current["attachments"], current["shared"]),
                         (private["rev"], BODY, [ATTACHMENT], False))

    def test_member_revocation_rejects_old_credentials_and_routed_requests(self):
        rev = self.grant(self.rev)
        payload, receipt, issued, late_route = self.seed_review(self.recipient_sessions)
        self.assertEqual(self.ok("revoke", self.admin, id=self.recipient["id"]), {"revoked": True})
        for token in self.recipient_sessions:
            for operation, args in (
                ("read", {"id": DOC["id"]}),
                ("review_get", {"target": late_route["target"]}),
                ("handoff_resolve", {"ref": issued["ref"]}),
                ("continuity_list", {"type": "review"}),
                ("review_save", payload),
                ("review_save", dict(payload, baseVersion=receipt["version"], request="g4-revoked-member-queue")),
                ("reading_save", dict(DOC, rev=rev, version=0, section="body", paragraph=1, marks=MARKS)),
            ):
                with self.subTest(operation=operation):
                    self.assertEqual(self.send(operation, token, **args), DENIED)
        self.assertEqual(self.read(self.main)["rev"], rev + 1)
        self.assert_hidden(self.pair(self.join(), "G4 switched account"))


class TeamStage17Conflicts(Stage17G4, unittest.TestCase):
    mode = "team"


class CloudStage17Conflicts(Stage17G4, unittest.TestCase):
    mode = "cloud"
