"""Service work before 20C: shared sources, notes on former texts, expired devices and synced reports."""
import json
import sqlite3
import time
import unittest
from contextlib import closing
from pathlib import Path
from unittest.mock import patch

import test_review_continuity as review
from packages.foundation.client import Replica
from packages.foundation.workspace import Workspace

NOT_FOUND, STALE = review.NOT_FOUND, review.STALE
TEXT_CHANGED = (404, {"error": "not_found", "changed": True})
DENIED = (403, {"error": "access_denied"})
EXPIRED = (403, {"error": "access_denied", "expired": True})
FIRST, SECOND = review.BODY.split("\n\n")
DAY = 86400


class SyncCases:
    serve = review.ReviewContinuityCases.serve
    post = review.ReviewContinuityCases.post
    setUp = review.ReviewContinuityCases.setUp
    send = review.ReviewContinuityCases.send
    call = review.ReviewContinuityCases.call
    join = review.ReviewContinuityCases.join
    put_doc = review.ReviewContinuityCases.put_doc
    source = review.ReviewContinuityCases.source
    change = review.ReviewContinuityCases.change

    def share(self, token, rev, member=None, key=review.DOC_ID):
        scope = dict(scope="member", member=member) if member else dict(scope="private")
        return self.call("share", token, id=key, rev=rev, **scope)["rev"]

    def mark(self, token, *marks, version=0, **extra):
        item = self.call("reader", token, kind="doc", id=review.DOC_ID)
        return self.call("reading_save", token, kind="doc", id=review.DOC_ID, rev=item["rev"], version=version,
                         section="body", paragraph=0,
                         marks=[dict(section="body", paragraph=index, note=note) for index, note in marks], **extra)

    def earlier(self, token):
        return self.call("reading_earlier", token, kind="doc", id=review.DOC_ID)

    def report(self, *sources, base=0, key="report", request=None, **extra):
        return dict(id=key, base=base, title="合成报告", body="合成结论。[1]", request=request or f"{key}-{base}",
                    sources=list(sources), **extra)

    def rows(self, sql):
        with closing(sqlite3.connect(self.space.path)) as db, db:
            return db.execute(sql).fetchall()

    # Sharing and review sessions

    def test_sharing_keeps_session_and_positions(self):
        other = self.join("member")
        rev = self.put_doc(self.primary)
        payload = self.change(self.source(self.primary))
        saved = self.call("review_save", self.primary, **payload)
        issued = self.call("handoff_issue", self.primary, type="review", target=review.TARGET, stateVersion=1)
        target = dict(kind="doc", id=review.DOC_ID)
        self.call("personal_patch", self.primary, target=target, sourceRev=rev, baseVersion=0, request="p",
                  set=dict(positions=dict(body=dict(rev=rev, section="body", paragraph=1))))
        shared = self.share(self.primary, rev, other["id"])
        self.assertGreater(shared, rev)
        latest = self.call("review_get", self.paired, target=review.TARGET)
        self.assertEqual(latest, dict(saved, content=payload["content"], sources=[dict(payload["sources"][0], rev=shared)]))
        self.assertEqual(len(self.call("continuity_list", self.paired, type="review")["items"]), 1)
        self.call("handoff_resolve", self.paired, ref=issued["ref"])
        self.assertEqual(self.call("personal_get", self.paired, target=target)["fields"]["positions"],
                         dict(body=dict(rev=shared, section="body", paragraph=1)))
        # The returned sources can be saved again as they are.
        again = dict(payload, sources=latest["sources"], baseVersion=1, request="again")
        self.assertEqual(self.call("review_save", self.paired, **again)["version"], 2)

        self.put_doc(self.primary, base=shared, body=review.BODY + "\n\n第三段。")
        self.assertNotIn("positions", self.call("personal_get", self.paired, target=target)["fields"])
        self.call("review_get", self.paired, target=review.TARGET)  # An own article, and the quoted paragraph is still there.

    def test_changed_text_is_not_a_lost_permission(self):
        rev = self.put_doc(self.owner)
        shared = self.share(self.owner, rev, self.member["id"])
        self.call("put", self.primary, id="own", title="本人资料", body="甲\n\n乙", base=0, request="own")
        payload = self.change(self.source(self.primary, key="own"), self.source(self.primary))
        self.call("review_save", self.primary, **payload)
        # Shared once more with someone else as well: another revision, the same text.
        shared = self.call("share", self.owner, id=review.DOC_ID, rev=shared, scope="member",
                           members=[self.member["id"], self.join("member")["id"]])["rev"]
        self.assertEqual(self.call("review_get", self.paired, target=review.TARGET)["sources"][1]["rev"], shared)

        self.call("put", self.primary, id="own", title="本人资料", body="改\n\n乙", base=1, request="own-2")
        self.assertEqual(self.send("review_get", self.paired, target=review.TARGET), TEXT_CHANGED)
        self.assertEqual(self.call("continuity_list", self.paired, type="review"), review.EMPTY_PAGE)
        # A lost source counts more than a changed one, whatever their order.
        self.share(self.owner, shared)
        self.assertEqual(self.send("review_get", self.paired, target=review.TARGET), NOT_FOUND)

    def test_edited_article_of_another_member_stays_closed_even_if_the_quote_remains(self):
        shared = self.share(self.owner, self.put_doc(self.owner), self.member["id"])
        self.call("review_save", self.primary, **self.change(self.source(self.primary)))
        edited = self.put_doc(self.owner, base=shared, body=FIRST + "\n\n改过的第二段。")
        self.assertEqual(self.send("review_get", self.primary, target=review.TARGET), NOT_FOUND)
        self.share(self.owner, edited, self.member["id"])
        self.assertEqual(self.send("review_get", self.primary, target=review.TARGET), TEXT_CHANGED)

    # Notes on former texts

    def test_earlier_marks_return_and_settle(self):
        rev = self.put_doc(self.primary)
        self.mark(self.primary, (0, "移走的"), (1, "删掉的"))
        self.assertEqual(self.earlier(self.paired)["items"], [])
        rev = self.put_doc(self.primary, base=rev, body="新的开头。\n\n" + FIRST)
        self.assertEqual(self.call("reader", self.paired, kind="doc", id=review.DOC_ID)["marks"], [])
        page = self.earlier(self.paired)
        self.assertEqual((page["rev"], page["version"], page["more"]), (rev, 0, False))
        items = {item["note"]: item for item in page["items"]}
        self.assertEqual({k: v for k, v in items["移走的"].items() if k != "id"},
                         dict(section="body", paragraph=0, note="移走的", places=[1], quote=FIRST))
        self.assertEqual((items["删掉的"]["places"], items["删掉的"]["quote"]), ([], SECOND))

        # Confirm one, keep the other through another edit, under the same name.
        self.mark(self.paired, (1, "移走的"), settled=[items["移走的"]["id"]])
        self.assertEqual(self.earlier(self.primary)["items"], [items["删掉的"]])
        self.put_doc(self.primary, base=rev, body="全部重写。")
        self.assertEqual({item["id"] for item in self.earlier(self.primary)["items"]}, {i["id"] for i in items.values()})
        self.mark(self.primary, settled=[i["id"] for i in items.values()])
        self.assertEqual(self.earlier(self.primary)["items"], [])
        # With the first text back, its own marks are the present ones.
        self.put_doc(self.primary, base=rev + 1)
        self.assertEqual(len(self.call("reader", self.primary, kind="doc", id=review.DOC_ID)["marks"]), 2)
        self.assertEqual(self.earlier(self.primary)["items"], [])

    def test_equal_paragraphs_keep_each_mark(self):
        rev = self.put_doc(self.primary, body="同\n\n同")
        self.mark(self.primary, (0, ""), (1, ""))
        self.put_doc(self.primary, base=rev, body="另一篇")
        first, second = self.earlier(self.primary)["items"]
        self.put_doc(self.primary, base=rev + 1, body="同\n\n同\n\n新")
        self.mark(self.primary, (0, ""), settled=[first["id"]])
        self.assertEqual([item["id"] for item in self.earlier(self.primary)["items"]], [second["id"]])
        # The one that was put back and the one still waiting both survive the next edit.
        self.put_doc(self.primary, base=rev + 2, body="又一篇")
        self.assertEqual(len(self.earlier(self.primary)["items"]), 2)

    def test_deleted_note_stays_deleted_after_an_undone_edit(self):
        rev = self.put_doc(self.primary)
        self.mark(self.primary, (0, "不要了"))
        rev = self.put_doc(self.primary, base=rev, body="改动")
        self.put_doc(self.primary, base=rev)
        self.mark(self.primary, version=1)
        self.assertEqual(self.earlier(self.primary)["items"], [])

    def test_note_put_back_by_an_older_client_is_settled(self):
        rev = self.put_doc(self.primary)
        self.mark(self.primary, (0, "手动放回"), (1, "等待"))
        self.put_doc(self.primary, base=rev, body="前言。\n\n" + review.BODY)
        self.mark(self.primary, (1, "手动放回"))
        self.mark(self.primary, version=1)
        self.assertEqual([item["note"] for item in self.earlier(self.primary)["items"]], ["等待"])

    def test_title_or_line_endings_do_not_move_marks(self):
        rev = self.put_doc(self.primary)
        self.mark(self.primary, (0, "留在原处"))
        self.put_doc(self.primary, base=rev, body=review.BODY.replace("\n", "\r\n"))
        self.assertEqual(len(self.call("reader", self.primary, kind="doc", id=review.DOC_ID)["marks"]), 1)
        self.assertEqual(self.earlier(self.primary)["items"], [])

    def test_removed_text_of_another_member_is_not_returned(self):
        shared = self.share(self.owner, self.put_doc(self.owner), self.member["id"])
        self.mark(self.primary, (0, "还在"), (1, "已删"))
        edited = self.put_doc(self.owner, base=shared, body="前言。\n\n" + FIRST)
        self.assertEqual(self.send("reading_earlier", self.primary, kind="doc", id=review.DOC_ID), NOT_FOUND)
        self.share(self.owner, edited, self.member["id"])
        items = {item["note"]: item for item in self.earlier(self.paired)["items"]}
        self.assertEqual((items["还在"]["quote"], items["还在"]["places"]), (FIRST, [1]))
        self.assertNotIn("quote", items["已删"])
        self.assertNotIn(SECOND, str(self.rows("SELECT * FROM earlier_marks")))
        self.assertEqual(self.earlier(self.owner)["items"], [])

    def test_notes_from_before_the_upgrade_come_back_without_quote(self):
        rev = self.put_doc(self.primary)
        self.mark(self.primary, (0, "旧笔记"), (1, ""))
        self.put_doc(self.primary, base=rev, body="改过。")
        self.rows("DROP TABLE earlier_marks")
        self.rows("DROP TABLE doc_texts")
        Workspace(self.space.path, self.mode)
        item, = self.earlier(self.primary)["items"]
        self.assertEqual((item["note"], item["paragraph"], item["places"], "quote" in item), ("旧笔记", 0, [], False))
        self.mark(self.primary, settled=[item["id"]])
        Workspace(self.space.path, self.mode)
        self.assertEqual(self.earlier(self.primary)["items"], [])

    # Marks on exact words

    def exact(self, token, words=None, key="m1", note="", version=0, target=None, **extra):
        target = target or dict(kind="doc", id=review.DOC_ID)
        item = self.call("reader", token, **target)
        if words is not None:
            index, text = next((i, part) for i, part in enumerate(item["body"].split("\n\n")) if words in part)
            start = text.index(words)
            extra["set"] = dict(extra.get("set", {}), marksByID={key: dict(
                section="body", paragraph=index, start=start, end=start + len(words), quote=words, note=note)})
        return dict(target=target, sourceRev=item["rev"], baseVersion=version, request=f"{key}-{version}", **extra)

    def exact_marks(self, token, key=review.DOC_ID):
        return self.call("personal_get", token, target=dict(kind="doc", id=key))["fields"].get("marksByID", {})

    def test_two_marks_in_one_paragraph_live_apart(self):
        other = self.join("member")
        rev = self.put_doc(self.primary)
        self.share(self.primary, rev, other["id"])
        first = self.exact(self.primary, FIRST[:3], note="甲")
        receipt = self.call("personal_patch", self.primary, **first)
        self.assertEqual(self.call("personal_patch", self.primary, **first), receipt)
        self.call("personal_patch", self.paired, **self.exact(self.paired, FIRST[1:4], "m2", "乙", 1))
        # A device that missed the second mark has to read again, and nothing is lost.
        self.assertEqual(self.send("personal_patch", self.primary, **self.exact(self.primary, FIRST[:2], "m3", "丙", 1)), STALE)
        self.mark(self.primary, (0, "段级"))
        marks = self.exact_marks(self.primary)
        self.assertEqual([(key, mark["quote"], mark["start"], mark["end"], mark["note"], mark["state"])
                          for key, mark in marks.items()],
                         [("m1", FIRST[:3], 0, 3, "甲", "current"), ("m2", FIRST[1:4], 1, 4, "乙", "current")])
        self.assertEqual(self.exact_marks(other["token"]), {})
        self.assertEqual(self.call("shelf_facets", self.primary)["lists"]["notes"], 1)
        self.call("personal_patch", self.primary, **self.exact(self.primary, version=2, set=dict(starred=True)))
        self.call("personal_patch", self.primary, **self.exact(self.primary, version=3, remove=["marksByID.m1"]))
        self.assertEqual(list(self.exact_marks(self.paired)), ["m2"])
        self.call("personal_patch", self.primary, **self.exact(self.primary, version=4, remove=["marksByID"]))
        fields = self.call("personal_get", self.primary, target=dict(kind="doc", id=review.DOC_ID))["fields"]
        self.assertEqual(fields, dict(starred=True))

    def test_exact_mark_input(self):
        self.put_doc(self.primary)
        good = self.exact(self.primary, FIRST[:3])
        mark = good["set"]["marksByID"]["m1"]
        for change in (dict(quote="别的字"), dict(end=mark["end"] + 1), dict(start=-1), dict(start=True), dict(paragraph=9),
                       dict(section="title"), dict(note="长" * 2001), dict(note=None), dict(extra=1),
                       dict(start=0, end=0, quote="")):
            with self.subTest(change=change):
                bad = dict(good, set=dict(marksByID=dict(m1=dict(mark, **change))))
                self.assertEqual(self.send("personal_patch", self.primary, **bad)[0], 400)
        for name in ("", "a.b", "字", "x" * 65):
            with self.subTest(name=name):
                self.assertEqual(self.send("personal_patch", self.primary, **dict(good, set=dict(marksByID={name: mark})))[0], 400)
        self.assertEqual(self.send("personal_patch", self.primary, **dict(good, remove=["marksByID.m1"]))[0], 400)
        self.assertEqual(self.send("personal_patch", self.primary, **dict(good, remove=["marksByID"]))[0], 400)
        preferences = dict(target=dict(kind="preferences"), baseVersion=0, request="p", set=good["set"])
        self.assertEqual(self.send("personal_patch", self.primary, **preferences)[0], 400)
        self.assertEqual(self.exact_marks(self.primary), {})
        with patch("packages.foundation.exact_marks.LIMIT", 1):
            self.call("personal_patch", self.primary, **good)
            self.assertEqual(self.send("personal_patch", self.primary, **self.exact(self.primary, FIRST[:2], "m2", version=1)),
                             (413, {"error": "too_many_marks"}))
            swap = self.exact(self.primary, FIRST[:2], "m2", version=1, remove=["marksByID.m1"])
            self.call("personal_patch", self.primary, **swap)
        self.assertEqual(list(self.exact_marks(self.primary)), ["m2"])

    def test_exact_marks_follow_the_samples(self):
        samples = json.loads((Path(__file__).parents[2] / "contracts/formats/mobile-samples.json").read_text(encoding="utf-8"))
        for number, sample in enumerate(samples["marks"]):
            with self.subTest(sample["why"]):
                key = f"sample-{number}"
                rev = self.call("put", self.primary, id=key, title="样例", body=sample["text"], base=0, request=key)["rev"]
                fields = {name: sample[name] for name in ("paragraph", "start", "end", "quote")}
                self.call("personal_patch", self.primary, **self.exact(
                    self.primary, key=key, target=dict(kind="doc", id=key),
                    set=dict(marksByID=dict(m=dict(fields, section="body", note="")))))
                if sample["edited"] != sample["text"]:
                    self.call("put", self.primary, id=key, title="样例", body=sample["edited"], base=rev, request=key + "-edit")
                mark = self.exact_marks(self.primary, key)["m"]
                self.assertEqual(mark["state"], sample["state"])
                self.assertEqual({name: mark[name] for name in ("paragraph", "start", "end") if name in mark}, sample.get("now", {}))

    def test_exact_mark_whose_words_are_gone(self):
        other = self.join("member")
        rev = self.put_doc(self.primary)
        rev = self.share(self.primary, rev, other["id"])
        for token in (self.primary, other["token"]):
            self.call("personal_patch", token, **self.exact(token, SECOND[:4], note="留着"))
        self.share(self.primary, self.put_doc(self.primary, body=FIRST, base=rev), other["id"])
        mine, theirs = self.exact_marks(self.primary)["m1"], self.exact_marks(other["token"])["m1"]
        self.assertEqual((mine["state"], mine["quote"], mine["note"]), ("changed", SECOND[:4], "留着"))
        self.assertNotIn("start", mine)
        self.assertEqual((theirs["state"], theirs["note"]), ("changed", "留着"))
        self.assertNotIn("quote", theirs)
        # Its note can still be edited, but not into a mark that never existed.
        edit = dict(marksByID=dict(m1=dict(note="改过")))
        self.call("personal_patch", other["token"], **self.exact(other["token"], version=1, set=edit))
        self.assertEqual(self.exact_marks(other["token"])["m1"]["note"], "改过")
        self.assertEqual(self.send("personal_patch", other["token"], **self.exact(
            other["token"], version=2, set=dict(marksByID=dict(m9=dict(note="无"))))), STALE)
        rev = self.call("read", self.primary, id=review.DOC_ID)["rev"]
        self.share(self.primary, rev)
        self.assertEqual(self.send("personal_get", other["token"], target=dict(kind="doc", id=review.DOC_ID)), NOT_FOUND)

    # Expired and removed devices

    def test_expiry_differs_from_removal(self):
        now = int(time.time())
        later = self.device["expires"]
        with patch("time.time", return_value=later):
            for operation in ("capabilities", "shelf", "pair_status", "review_get", "report_get"):
                self.assertEqual(self.send(operation, self.paired), EXPIRED, operation)
            listed = self.call("devices", self.primary)
            self.assertEqual((listed["items"], [row["id"] for row in listed["expired"]]), ([], [self.device["id"]]))
            self.call("unpair", self.primary, id=self.device["id"])
            self.assertEqual(self.send("capabilities", self.paired), DENIED)
        self.assertGreater(later, now)

    def test_expiry_ends_with_membership_time_or_leaving(self):
        later = self.device["expires"]
        with patch("time.time", return_value=later + 90 * DAY - 1):
            self.assertEqual(self.send("capabilities", self.paired), EXPIRED)
        with patch("time.time", return_value=later + 90 * DAY):
            self.assertEqual(self.send("capabilities", self.paired), DENIED)
        ticket = self.call("pair", self.primary)
        phone = self.call("redeem", ticket["pairing"], label="另一台")
        with patch("time.time", return_value=phone["expires"]):
            self.assertEqual(self.send("shelf", phone["token"]), EXPIRED)
            self.call("pair_leave", phone["token"])
            self.assertEqual(self.send("shelf", phone["token"]), DENIED)
        phone = self.call("redeem", self.call("pair", self.primary)["pairing"], label="第三台")
        self.call("revoke", self.owner, id=self.member["id"], rev=1)
        with patch("time.time", return_value=phone["expires"]):
            self.assertEqual(self.send("shelf", phone["token"]), DENIED)

    # Reports

    def test_report_round_trip_and_editions(self):
        for token, save in ((self.owner, True), (self.paired, True), (self.join("guest")["token"], False)):
            self.assertEqual(self.call("capabilities", token)["reports"], dict(version=1, save=save))
        rev = self.put_doc(self.primary)
        anchor = self.source(self.primary, paragraph=1)
        first = self.report(anchor, session="review-session")
        saved = self.call("report_save", self.paired, **first)
        self.assertEqual(saved, dict(id="report", rev=1))
        self.assertEqual(self.call("report_save", self.primary, **first), saved)
        self.assertEqual(self.send("report_save", self.primary, **dict(first, title="另一个")), review.CHANGED)
        got = self.call("report_get", self.primary, id="report")
        self.assertEqual(got, dict(id="report", title="合成报告", rev=1, session="review-session", next=None, sources=[
            dict(anchor, state="current", title="合成复盘来源")]))
        shelf = self.call("shelf", self.primary, category="报告")["items"]
        self.assertEqual([item["id"] for item in shelf], ["report"])

        rev = self.put_doc(self.primary, base=rev, body="插入。\n\n" + review.BODY)
        place, = self.call("report_get", self.primary, id="report")["sources"]
        self.assertEqual((place["state"], place["paragraph"], place["rev"]), ("moved", 2, rev))
        self.put_doc(self.primary, base=rev, body="重写。")
        place, = self.call("report_get", self.primary, id="report")["sources"]
        self.assertEqual((place["state"], place["quote"], "paragraph" in place), ("changed", SECOND, False))

        second = self.report(self.source(self.primary), key="report-2", previous="report")
        self.call("report_save", self.primary, **second)
        self.assertEqual(self.call("report_get", self.primary, id="report-2")["previous"], "report")
        self.assertEqual(self.call("report_get", self.primary, id="report")["rev"], 1)
        self.assertEqual(self.send("report_save", self.primary, **self.report(base=1, key="report-2", previous="x")), STALE)
        self.call("report_save", self.primary, **self.report(base=1, key="report-2"))
        self.assertEqual(self.call("report_get", self.primary, id="report-2")["previous"], "report")

    def test_report_checks_its_input(self):
        self.put_doc(self.primary)
        anchor = self.source(self.primary)
        for change, expected in (
            (dict(sources=[dict(anchor, quote="没有这段")]), STALE), (dict(sources=[dict(anchor, id="missing")]), NOT_FOUND),
            (dict(sources=[anchor] * 51), (400, {"error": "invalid_request"})), (dict(id=review.DOC_ID, base=1), (409, {"error": "not_report"})),
            (dict(previous=review.DOC_ID), (409, {"error": "not_report"})), (dict(previous="missing"), NOT_FOUND),
            (dict(extra=1), (400, {"error": "invalid_request"})), (dict(base=3), STALE),
        ):
            self.assertEqual(self.send("report_save", self.primary, **dict(self.report(anchor), **change)), expected, change)
        self.assertEqual(self.send("report_get", self.primary, id=review.DOC_ID), NOT_FOUND)
        self.assertEqual(self.send("report_save", self.join("guest")["token"], **self.report()), (403, {"error": "read_only"}))
        self.call("report_save", self.primary, **self.report())
        self.assertEqual(self.send("report_save", self.owner, **self.report(base=1)), (403, {"error": "not_owner"}))
        # A report uploaded by an older client has no list of sources.
        self.call("put", self.primary, id="plain", title="旧报告", body="正文", base=0, request="plain", category="报告")
        self.assertEqual(self.call("report_get", self.primary, id="plain")["sources"], [])
        self.call("report_save", self.primary, **self.report(anchor, base=1, key="plain"))

    def assert_closed(self, token, key="report"):
        for operation, args in (("reader", dict(kind="doc", id=key)), ("read", dict(id=key)), ("report_get", dict(id=key)),
                                ("personal_get", dict(target=dict(kind="doc", id=key)))):
            self.assertEqual(self.send(operation, token, **args), NOT_FOUND, operation)
        self.assertEqual(self.call("versions", token, ids=[key]), {})
        for operation in ("shelf", "pull", "search"):
            self.assertNotIn(key, [item["id"] for item in self.call(operation, token)["items"]], operation)

    def test_report_closes_with_a_lost_source_and_opens_again(self):
        shared = self.share(self.owner, self.put_doc(self.owner), self.member["id"])
        self.call("report_save", self.primary, **self.report(self.source(self.primary)))
        chained = self.source(self.primary, key="report")
        self.call("report_save", self.primary, **self.report(chained, key="summary"))
        # Neither quoting itself nor dropping the sources opens a report for good.
        self.call("report_save", self.primary, **self.report(chained, base=1))
        self.call("report_save", self.primary, **self.report(base=2))
        self.call("label", self.primary, id="report", category="论文", source="")
        self.assertEqual(self.call("report_get", self.primary, id="report")["sources"], [])
        self.call("report_save", self.primary, **self.report(self.source(self.primary), base=3))
        shared = self.share(self.owner, shared)
        for key in ("report", "summary"):
            self.assert_closed(self.primary, key)
            self.assert_closed(self.paired, key)
        self.assertEqual(self.send("put", self.primary, id="report", title="改", body="改", base=4, request="blind"), NOT_FOUND)
        self.assertEqual(self.send("report_save", self.primary, **self.report(base=4)), NOT_FOUND)
        if self.mode == "cloud":
            self.assertEqual(self.call("account_export", self.primary)["documents"], 0)
            self.assertEqual(self.send("publication_prepare", self.primary, id="report"), NOT_FOUND)
        self.share(self.owner, shared, self.member["id"])
        self.assertEqual(self.call("report_get", self.paired, id="report")["sources"][0]["state"], "current")
        self.assertEqual(self.call("reader", self.paired, kind="doc", id="summary")["body"], "合成结论。[1]")

    def test_closed_report_does_not_stop_a_replica(self):
        shared = self.share(self.owner, self.put_doc(self.owner), self.member["id"])
        self.call("report_save", self.primary, **self.report(self.source(self.primary)))
        replica = Replica(":memory:", lambda op, **data: self.space.call(op, self.primary, data))
        self.addCleanup(replica.db.close)
        replica.sync()
        replica.edit("report", "合成报告", "离线修改")
        replica.edit("z-later", "另一篇", "也要上传")
        self.share(self.owner, shared)
        self.assertEqual(replica.sync(), [])
        self.assertEqual(replica.rejected, {"report": "not_found"})
        self.assertEqual(self.call("read", self.primary, id="z-later")["body"], "也要上传")

    def test_report_shared_onward_does_not_carry_foreign_text(self):
        reader = self.join("member")
        shared = self.share(self.owner, self.put_doc(self.owner), self.member["id"])
        self.call("put", self.primary, id="own", title="本人资料", body="本人原文", base=0, request="own")
        self.call("report_save", self.primary, **self.report(self.source(self.primary), self.source(self.primary, key="own")))
        self.share(self.primary, 1, reader["id"], key="report")
        self.assert_closed(reader["token"])
        self.call("share", self.owner, id=review.DOC_ID, rev=shared, scope="member",
                  members=[self.member["id"], reader["id"]])
        got = self.call("report_get", reader["token"], id="report")
        self.assertEqual([source["state"] for source in got["sources"]], ["current", "unavailable"])
        self.assertNotIn("本人原文", str(got))
        self.assertEqual(got["sources"][1], dict(state="unavailable"))

    def test_long_sources_come_in_parts(self):
        self.put_doc(self.primary)
        self.call("put", self.primary, id="own", title="本人资料", body="本人原文", base=0, request="own")
        self.call("report_save", self.primary, **self.report(self.source(self.primary), self.source(self.primary, key="own")))
        with patch("packages.foundation.reports.TEXT", 1):
            page = self.call("report_get", self.primary, id="report")
            self.assertEqual((len(page["sources"]), page["next"]), (1, 1))
            page = self.call("report_get", self.primary, id="report", after=1)
            self.assertEqual((page["sources"][0]["id"], page["next"]), ("own", None))
            self.assertEqual(self.send("report_save", self.primary, **self.report(self.source(self.primary), key="big")),
                             (413, {"error": "too_large"}))

    def test_deleting_the_session_keeps_the_report(self):
        self.put_doc(self.primary)
        anchor = self.source(self.primary)
        self.call("review_save", self.primary, **self.change(anchor))
        self.call("report_save", self.primary, **self.report(anchor, session="review-session"))
        self.call("review_delete", self.primary, target=review.TARGET, baseVersion=1, request="gone")
        self.assertEqual(self.call("report_get", self.paired, id="report")["session"], "review-session")


class TeamSyncTests(SyncCases, unittest.TestCase):
    mode = "team"


class CloudSyncTests(SyncCases, unittest.TestCase):
    mode = "cloud"


if __name__ == "__main__":
    unittest.main()
