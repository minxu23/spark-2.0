"""Stage 16 review acceptance through Team and Cloud's local HTTP dispatch."""

import secrets
import tempfile
import time
import unittest
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
from threading import Barrier
from unittest.mock import Mock, patch

import test_membership_service
from packages.foundation.workspace import Workspace


DOC_ID = "review-source"
QUOTE = "第一段合成复盘材料。"
BODY = QUOTE + "\n\n第二段合成复盘材料。"
SUMMARY = "合成节目小结。"
VIDEO = "Stg16Review"
TARGET = {"kind": "session", "id": "review-session"}
DEVICE_LABEL = "合成配对设备"
EMPTY_PAGE = {"items": [], "next": None}
NOT_FOUND = (404, {"error": "not_found"})
STALE = (409, {"error": "revision_conflict"})
CHANGED = (409, {"error": "request_changed"})


class ReviewContinuityCases:
    serve = test_membership_service.MembershipService.serve
    post = test_membership_service.MembershipService.post

    def setUp(self):
        root = Path(self.enterContext(tempfile.TemporaryDirectory(prefix="spark-review-")))
        self.owner = secrets.token_urlsafe(32)
        self.space = Workspace(root / "review.sqlite", self.mode, owner=self.owner, enabled=True, quota=8)
        self.server = self.enterContext(self.serve(self.space))
        self.member = self.join("member")
        self.primary = self.member["token"]
        ticket = self.call("pair", self.primary)
        self.device = self.call("redeem", ticket["pairing"], label=DEVICE_LABEL)
        self.paired = self.device["token"]

    def send(self, operation, token, **payload):
        return self.post(self.server, operation, token, **payload)

    def call(self, operation, token, **payload):
        status, response = self.send(operation, token, **payload)
        self.assertEqual(status, 200, (operation, response))
        return response

    def join(self, role):
        ticket = self.call("invite", self.owner, role=role)
        return self.call("join", ticket["invitation"])

    def put_doc(self, token, *, body=BODY, base=0):
        return self.call("put", token, id=DOC_ID, title="合成复盘来源", body=body,
                         base=base, request=f"doc-{base}")["rev"]

    def source(self, token, kind="doc", key=DOC_ID, section="body", paragraph=0):
        reader = self.call("reader", token, kind=kind, id=key)
        return dict(kind=kind, id=key, rev=reader["rev"], section=section, paragraph=paragraph,
                    quote=reader[section].split("\n\n")[paragraph])

    def change(self, *sources, request="save-first", base=0):
        return dict(target=TARGET, request=request, baseVersion=base, sources=list(sources),
                    content=dict(title="合成复盘", messages=[
                        dict(id="question", role="user", text="请复盘。", sourceIndices=[]),
                        dict(id="answer", role="assistant", text="合成引用回答。", sourceIndices=[0]),
                    ], draft="显式同步的合成草稿。"))

    def issue(self, token, version):
        return self.call("handoff_issue", token, type="review", target=TARGET, stateVersion=version)

    def activity(self, token):
        return self.call("continuity_list", token, type="review")

    def assert_state(self, token, payload, receipt):
        self.assertEqual(self.call("review_get", token, target=payload["target"]),
                         dict(receipt, sources=payload["sources"], content=payload["content"]))

    def assert_unrecoverable(self, issued, answer=NOT_FOUND):
        for token in (self.primary, self.paired):
            self.assertEqual(self.send("review_get", token, target=TARGET), answer)
            self.assertEqual(self.activity(token), EMPTY_PAGE)
            self.assertEqual(self.send("handoff_resolve", token, ref=issued["ref"]), NOT_FOUND)

    def race(self, left, right):
        barrier = Barrier(2, timeout=3)

        def post_at_barrier(request):
            operation, token, payload = request
            barrier.wait()
            return self.send(operation, token, **payload)

        with ThreadPoolExecutor(max_workers=2) as pool:
            first = pool.submit(post_at_barrier, left)
            second = pool.submit(post_at_barrier, right)
            return first.result(timeout=10), second.result(timeout=10)

    def test_capability_version_and_roles(self):
        for token, review, paired in (
            (self.owner, True, False),
            (self.primary, True, False),
            (self.paired, True, True),
            (self.join("guest")["token"], False, False),
        ):
            with self.subTest(review=review, paired=paired):
                caps = self.call("capabilities", token)
                self.assertEqual(caps["service"], self.mode)
                self.assertIs(caps["paired"], paired)
                continuity = caps["continuity"]
                self.assertIs(type(continuity["version"]), int)
                self.assertEqual(continuity["version"], 1)
                for feature in ("review", "recent", "handoff"):
                    self.assertIs(continuity[feature], review)

    def test_review_round_trip_activity_handoff_and_source_paragraphs(self):
        self.put_doc(self.primary)
        job = self.call("submit", self.primary, video=VIDEO, allowAudio=False, request="synthetic-job")
        processor = Mock()
        processor.run.side_effect = [dict(transcript=BODY, highlights="合成要点", source="youtube"),
                                     dict(summary=SUMMARY)]
        self.assertTrue(self.space.step(processor))
        self.assertTrue(self.space.step(processor))
        self.assertEqual(processor.run.call_count, 2)
        jobs = self.call("jobs", self.primary)
        self.assertEqual([(row["id"], row["state"]) for row in jobs["items"]], [(job["id"], "done")])
        quota = self.call("preview", self.primary, video=VIDEO, allowAudio=False)["remaining"]

        paragraph = self.source(self.primary, paragraph=1)
        summary = self.source(self.primary, kind="job", key=job["id"], section="summary")
        payload = self.change(paragraph, summary)
        payload["content"]["messages"][1]["sourceIndices"] = [1, 0]
        now = int(time.time())
        with patch("time.time", return_value=now):
            saved = self.call("review_save", self.primary, **payload)
            self.assertEqual(saved, {"version": 1, "confirmedAt": now})
            issued = self.issue(self.primary, saved["version"])

        self.assertEqual(set(issued), {"workspace", "ref", "expires"})
        self.assertEqual(issued["workspace"], self.call("capabilities", self.paired)["workspace"])
        self.assertEqual(issued["expires"], now + 300)
        self.assertEqual(self.send("handoff_issue", self.primary, type="review", target=TARGET,
                                   stateVersion=0), STALE)
        expected = dict(type="review", target=TARGET, stateVersion=1, expires=issued["expires"])
        with patch("time.time", return_value=issued["expires"] - 1):
            for _ in range(2):
                resolved = self.call("handoff_resolve", self.paired, ref=issued["ref"])
                self.assertEqual(resolved, expected)
                self.assert_state(self.paired, dict(payload, target=resolved["target"]), saved)
        with patch("time.time", return_value=issued["expires"]):
            self.assertEqual(self.send("handoff_resolve", self.paired, ref=issued["ref"]), NOT_FOUND)
            self.assert_state(self.paired, payload, saved)

        page = self.activity(self.paired)
        self.assertIsNone(page["next"])
        activity, = page["items"]
        self.assertEqual({k: activity[k] for k in ("type", "target", "stateVersion", "confirmedAt")},
                         dict(type="review", target=TARGET, stateVersion=1, confirmedAt=now))
        self.assert_state(self.paired, dict(payload, target=activity["target"]), saved)
        for anchor in payload["sources"]:
            self.assertEqual(self.source(self.paired, anchor["kind"], anchor["id"],
                                         anchor["section"], anchor["paragraph"]), anchor)

        replaced = dict(payload, request="save-second", baseVersion=1,
                        content=dict(title="设备确认后的复盘", messages=[]))
        previous_ref = self.issue(self.primary, 1)
        updated = self.call("review_save", self.paired, **replaced)
        self.assertEqual(updated["version"], 2)
        self.assert_state(self.primary, replaced, updated)
        activity2, = self.activity(self.primary)["items"]
        self.assertEqual(activity2["deviceLabel"], DEVICE_LABEL)
        self.assertEqual(activity2["stateVersion"], 2)
        self.assertEqual(activity2["target"], TARGET)
        self.assertEqual(self.send("handoff_resolve", self.paired, ref=previous_ref["ref"]), NOT_FOUND)
        self.assertEqual(self.call("jobs", self.primary), jobs)
        self.assertEqual(self.call("preview", self.paired, video=VIDEO, allowAudio=False)["remaining"], quota)
        processor.run.reset_mock()
        self.assertFalse(self.space.step(processor))
        processor.run.assert_not_called()

    def test_account_isolation_guest_and_unpaired_device(self):
        self.put_doc(self.primary)
        anchor = self.source(self.primary)
        payload = self.change(anchor)
        saved = self.call("review_save", self.primary, **payload)
        issued = self.issue(self.primary, 1)
        other = self.join("member")
        guest = self.join("guest")["token"]
        issue = dict(type="review", target=TARGET, stateVersion=1)
        delete = dict(target=TARGET, baseVersion=1, request="delete-permission")
        # A known session ID and its valid source anchor do not grant access.
        for operation, args in (
            ("review_get", dict(target=TARGET)),
            ("review_save", payload),
            ("review_delete", delete),
            ("handoff_issue", issue),
            ("handoff_resolve", dict(ref=issued["ref"])),
            ("continuity_list", dict(type="review")),
        ):
            with self.subTest(operation=operation):
                self.assertEqual(self.send(operation, guest, **args), (403, {"error": "read_only"}))
                if operation == "review_delete":
                    missing = dict(args, target=dict(TARGET, id="missing-session"))
                    response = self.send(operation, other["token"], **args)
                    self.assertIn(response, (NOT_FOUND, STALE))
                    self.assertEqual(response, self.send(operation, other["token"], **missing))
                elif operation != "continuity_list":
                    self.assertEqual(self.send(operation, other["token"], **args), NOT_FOUND)
        self.assertEqual(self.activity(other["token"]), EMPTY_PAGE)

        self.call("unpair", self.primary, id=self.device["id"])
        for operation, args in (
            ("review_get", dict(target=TARGET)),
            ("review_save", payload),
            ("review_delete", delete),
            ("continuity_list", dict(type="review")),
            ("handoff_issue", issue),
            ("handoff_resolve", dict(ref=issued["ref"])),
        ):
            with self.subTest(unpaired_operation=operation):
                self.assertEqual(self.send(operation, self.paired, **args),
                                 (403, {"error": "access_denied"}))
        self.assert_state(self.primary, payload, saved)

        # Even with the same session ID and request, a second member owns a separate session.
        self.call("share", self.primary, id=DOC_ID, rev=anchor["rev"], scope="member", member=other["id"])
        shared_anchor = self.source(other["token"])
        other_payload = self.change(shared_anchor)
        other_payload["content"]["title"] = "另一成员的合成复盘"
        other_saved = self.call("review_save", other["token"], **other_payload)
        self.assertEqual(other_saved["version"], 1)
        self.assert_state(other["token"], other_payload, other_saved)
        self.assertEqual(self.send("handoff_resolve", other["token"], ref=issued["ref"]), NOT_FOUND)

    def check_source_access_ends(self, revoke):
        now = int(time.time())
        rev = self.put_doc(self.owner)
        with patch("time.time", return_value=now) as clock:
            shared = self.call("share", self.owner, id=DOC_ID, rev=rev, scope="member",
                               member=self.member["id"], seconds=30)
            payload = self.change(self.source(self.primary))
            saved = self.call("review_save", self.primary, **payload)
            issued = self.issue(self.primary, saved["version"])
            self.assert_state(self.paired, payload, saved)
            self.assertEqual(len(self.activity(self.paired)["items"]), 1)
            self.call("handoff_resolve", self.paired, ref=issued["ref"])
            if revoke:
                self.call("share", self.owner, id=DOC_ID, rev=shared["rev"], scope="private")
            else:
                clock.return_value = now + 30

            self.assertEqual(self.send("reader", self.paired, kind="doc", id=DOC_ID), NOT_FOUND)
            self.assert_unrecoverable(issued)
            self.assertEqual(self.send("review_save", self.paired,
                                       **dict(payload, request="offline", baseVersion=saved["version"])),
                             NOT_FOUND)
            self.assertEqual(self.send("handoff_issue", self.primary, type="review", target=TARGET,
                                       stateVersion=saved["version"]), NOT_FOUND)

    def test_source_revocation(self):
        self.check_source_access_ends(revoke=True)

    def test_source_grant_expiry(self):
        self.check_source_access_ends(revoke=False)

    def test_source_edition_change_invalidates_old_quote_and_handoff(self):
        rev = self.put_doc(self.primary)
        old = self.change(self.source(self.primary))
        saved = self.call("review_save", self.primary, **old)
        issued = self.issue(self.primary, saved["version"])
        self.call("handoff_resolve", self.paired, ref=issued["ref"])
        self.put_doc(self.primary, base=rev, body="新稿插入段。\n\n" + BODY)
        self.assert_unrecoverable(issued, (404, {"error": "not_found", "changed": True}))
        self.assertIn(self.send("review_save", self.paired,
                                **dict(old, request="stale-source", baseVersion=1)), (NOT_FOUND, STALE))
        current = self.source(self.paired, paragraph=1)
        self.assertEqual(current["quote"], QUOTE)
        fixed = dict(self.change(current, request="new-anchor"), target=dict(TARGET, id="new-review"))
        confirmed = self.call("review_save", self.paired, **fixed)
        self.assertEqual(confirmed["version"], 1)
        self.assert_state(self.primary, fixed, confirmed)
        self.assertEqual(self.send("handoff_resolve", self.primary, ref=issued["ref"]), NOT_FOUND)

    def test_provenance_cannot_be_removed_and_quotes_use_consistent_whitespace(self):
        rev = self.put_doc(self.primary)
        first = self.source(self.primary)
        second = self.source(self.primary, paragraph=1)
        payload = self.change(dict(first, quote=" " + first["quote"] + "\r\n"), second)
        self.call("review_save", self.primary, **payload)
        for i, sources in enumerate(([second], [second, first], [first])):
            self.assertEqual(self.send("review_save", self.paired, **dict(
                payload, request=f"strip-{i}", sources=sources, baseVersion=1)), STALE)
        self.put_doc(self.primary, base=rev, body=BODY + "\n\n第三段。")
        updated = [self.source(self.primary, paragraph=n) for n in range(2)]
        result = self.call("review_save", self.paired, **dict(
            payload, request="reanchor", sources=updated, baseVersion=1))
        self.assertEqual(result["version"], 2)

    def test_delete_replay_and_offline_writes_cannot_resurrect_session(self):
        self.put_doc(self.primary)
        anchor = self.source(self.primary)
        original = self.change(anchor)
        saved = self.call("review_save", self.primary, **original)
        issued = self.issue(self.paired, saved["version"])
        deletion = dict(target=TARGET, baseVersion=saved["version"], request="delete-session")
        self.assertEqual(self.send("review_delete", self.paired, **dict(deletion, baseVersion=0)), STALE)
        receipt = self.call("review_delete", self.paired, **deletion)
        self.assertEqual(receipt, {"version": 2, "deleted": True})
        self.assertEqual(self.call("review_delete", self.primary, **deletion), receipt)
        self.assertEqual(self.send("review_delete", self.primary, **dict(deletion, baseVersion=2)), CHANGED)
        for base in (0, saved["version"], receipt["version"]):
            with self.subTest(base=base):
                self.assertIn(self.send("review_save", self.paired,
                                        **self.change(anchor, request=f"offline-{base}", base=base)),
                              (NOT_FOUND, STALE))
        # A retry may return a receipt but must never write through the deletion.
        replay = self.send("review_save", self.paired, **original)
        self.assertIn(replay, ((200, saved), NOT_FOUND, STALE))
        self.assert_unrecoverable(issued)
        self.assertEqual(self.source(self.primary), anchor)

    def test_request_id_is_scoped_to_operation(self):
        self.put_doc(self.primary)
        payload = self.change(self.source(self.primary), request="same-id")
        saved = self.call("review_save", self.primary, **payload)
        deletion = dict(target=TARGET, baseVersion=saved["version"], request=payload["request"])
        deleted = self.call("review_delete", self.paired, **deletion)
        self.assertEqual(deleted, {"version": 2, "deleted": True})
        self.assertEqual(self.call("review_delete", self.primary, **deletion), deleted)

    def test_wire_validation_and_full_paragraph_anchors(self):
        paragraphs = [f"合成材料第 {index} 段。" for index in range(21)]
        self.put_doc(self.primary, body="\n\n".join(paragraphs))
        first = self.source(self.primary)
        anchors = [dict(first, paragraph=index, quote=quote) for index, quote in enumerate(paragraphs)]
        valid = self.change(*anchors[:20])
        content = dict(title="中" * 120, messages=[])
        valid["content"] = content
        invalid_cases = (
            ("no sources", dict(sources=[])),
            ("too many sources", dict(sources=anchors)),
            ("empty title", dict(content=dict(content, title=""))),
            ("long title", dict(content=dict(content, title="中" * 121))),
            ("wrong target", dict(target=dict(TARGET, kind="doc"))),
            ("unsupported source", dict(sources=[dict(first, kind="session")])),
            ("unsupported section", dict(sources=[dict(first, section="raw")])),
            ("wrong paragraph", dict(sources=[dict(first, paragraph=1)])),
            ("partial quote", dict(sources=[dict(first, quote=first["quote"][:-1])])),
            ("missing indices", dict(content=dict(content, messages=[
                dict(id="m1", role="user", text="合成消息"),
            ]))),
            ("index outside sources", dict(content=dict(content, messages=[
                dict(id="m1", role="assistant", text="合成回答", sourceIndices=[20]),
            ]))),
        )
        for name, override in invalid_cases:
            with self.subTest(case=name):
                status, result = self.send("review_save", self.paired, **dict(valid, **override))
                self.assertIn(status, (400, 409) if name in ("wrong paragraph", "partial quote") else (400,),
                              result)
        self.assertEqual(self.activity(self.primary), EMPTY_PAGE)
        saved = self.call("review_save", self.paired, **valid)
        self.assertEqual(saved["version"], 1)
        self.assert_state(self.primary, valid, saved)

    def test_concurrent_replays_and_competing_drafts(self):
        self.put_doc(self.primary)
        anchor = self.source(self.primary)
        initial = self.change(anchor)
        first, second = self.race(("review_save", self.primary, initial), ("review_save", self.paired, initial))
        self.assertEqual(first[0], 200, first)
        self.assertEqual(first, second)
        self.assertEqual(first[1]["version"], 1)

        left = self.change(anchor, request="left", base=1)
        right = self.change(anchor, request="right", base=1)
        left["content"]["draft"] = "主端并发草稿。"
        right["content"]["draft"] = "配对端并发草稿。"
        l_result, r_result = self.race(("review_save", self.primary, left), ("review_save", self.paired, right))
        self.assertCountEqual([l_result[0], r_result[0]], [200, 409])
        winner, loser = (left, right) if l_result[0] == 200 else (right, left)
        receipt, rejected = (l_result[1], r_result) if l_result[0] == 200 else (r_result[1], l_result)
        self.assertEqual(rejected, STALE)
        self.assertEqual(receipt["version"], 2)
        self.assert_state(self.primary, winner, receipt)
        self.assert_state(self.paired, winner, receipt)
        self.assertEqual(self.call("review_save", self.paired, **winner), receipt)
        self.assertEqual(self.send("review_save", self.paired, **dict(loser, request=winner["request"])), CHANGED)
        activity, = self.activity(self.paired)["items"]
        self.assertEqual(activity["stateVersion"], 2)


class TeamReviewContinuityTests(ReviewContinuityCases, unittest.TestCase):
    mode = "team"


class CloudReviewContinuityTests(ReviewContinuityCases, unittest.TestCase):
    mode = "cloud"

    def test_pending_and_frozen_account_cannot_use_review(self):
        self.put_doc(self.primary)
        payload = self.change(self.source(self.primary))
        saved = self.call("review_save", self.primary, **payload)
        issued = self.issue(self.primary, saved["version"])
        self.call("account_delete_request", self.primary, primaryToken=self.primary, confirm=True)
        now = int(time.time())
        for days, state in ((0, "pending"), (31, "frozen")):
            with self.subTest(state=state), patch("time.time", return_value=now + days * 86400):
                caps = self.call("capabilities", self.primary)["continuity"]
                self.assertIs(caps["review"], False)
                denied = (403, {"error": f"account_{state}"})
                for operation, args in (
                    ("review_get", dict(target=TARGET)),
                    ("review_save", payload),
                    ("review_delete", dict(target=TARGET, baseVersion=saved["version"], request="delete")),
                    ("continuity_list", dict(type="review")),
                    ("handoff_resolve", dict(ref=issued["ref"])),
                ):
                    self.assertEqual(self.send(operation, self.primary, **args), denied)
                    # Devices may already have been revoked by the deletion request.
                    self.assertIn(self.send(operation, self.paired, **args),
                                  (denied, (403, {"error": "access_denied"})))


if __name__ == "__main__":
    unittest.main()
