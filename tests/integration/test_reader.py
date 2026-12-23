"""Reader API contract on isolated Team and Cloud workspaces."""

import json
import tempfile
import unittest
from datetime import date, datetime, time
from pathlib import Path
from unittest.mock import patch

import test_membership_service
from packages.foundation.workspace import emit
from servers.service import service


DENIED = (403, 404)
INVALID = (400,)
BODY = "合成正文第一段\n\n合成正文第二段"
SUMMARY = "合成小结第一段\n\n合成小结第二段"


def mark(paragraph, note="", section="body"):
    return {"section": section, "paragraph": paragraph, "note": note}


def reading_change(reader, paragraph=0, marks=(), *, section="body"):
    return {
        **{key: reader[key] for key in ("kind", "id", "rev", "version")},
        "section": section,
        "paragraph": paragraph,
        "marks": list(marks),
    }


def identities(page):
    return [(row["kind"], row["id"]) for row in page["items"]]


class ReaderCases:
    serve = test_membership_service.MembershipService.serve
    post = test_membership_service.MembershipService.post

    def setUp(self):
        root = Path(self.enterContext(tempfile.TemporaryDirectory()))
        with patch("packages.foundation.automation.start", return_value=None):
            self.owner = self.enterContext(service(root, self.mode, initialize=True))
        self.server = self.enterContext(self.serve(self.owner.workspace))

    def call(self, operation, token=None, **data):
        token = self.owner.token if token is None else token
        status, result = self.post(self.server, operation, token, **data)
        self.assertEqual(status, 200, (operation, result))
        return result

    def reject(self, expected, operation, token, **data):
        status, result = self.post(self.server, operation, token, **data)
        self.assertIn(status, expected, (operation, result))

    def join(self, role="member"):
        return self.call("join", self.call("invite", role=role)["invitation"])

    def put(self, key, *, token=None, title=None, body=BODY, base=0):
        return self.call("put", token, id=key, title=key if title is None else title,
                         body=body, base=base, request=f"reader-{key}-{base}")

    def seed_job(self, owner, key, *, state="done", title=None, body=BODY,
                 summary=SUMMARY, at=None):
        # Seed an existing task result without submitting a job or invoking a worker.
        if at is None:
            at = int(datetime.now().timestamp())
        with self.owner.workspace.transaction() as db:
            db.execute(
                "INSERT INTO jobs(id,owner,request,payload,state,transcript,summary,source,created) "
                "VALUES(?,?,?,?,?,?,?,?,?)",
                (key, owner, key, json.dumps({"video": "abcdefghijk", "allowAudio": False}),
                 state, body, summary if state == "done" else None, "youtube", at),
            )
            db.execute("INSERT INTO job_titles(job,title) VALUES(?,?)", (key, title or key))
            db.execute("INSERT INTO job_versions(job,revision) VALUES(?,?)", (key, 4))
            emit(db, owner, state, key, at=at)

    def shelf(self, token=None, *, query="", after="", today=0):
        page = self.call("shelf", token, query=query, after=after, today=today)
        self.assertIsInstance(page["items"], list)
        self.assertLessEqual(len(page["items"]), 100)
        if page["next"] is not None:
            self.assertIsInstance(page["next"], str)
            self.assertTrue(page["next"])
        for item in page["items"]:
            self.assertIn(item["kind"], ("doc", "job"))
            self.assertIsInstance(item["id"], str)
            self.assertIsInstance(item["title"], str)
            self.assertIs(type(item["rev"]), int)
            self.assertIs(type(item["updated"]), int)
        return page

    def reader(self, kind, key, token=None):
        page = self.call("reader", token, kind=kind, id=key)
        self.assertEqual((page["kind"], page["id"]), (kind, key))
        self.assertIs(type(page["version"]), int)
        self.assertIn(page["section"], ("body", "summary"))
        self.assertIs(type(page["paragraph"]), int)
        self.assertGreaterEqual(page["paragraph"], 0)
        self.assertIsInstance(page["marks"], list)
        return page

    def assert_saved(self, change, receipt, page):
        self.assertEqual(page["version"], receipt["version"])
        self.assertNotEqual(page["version"], change["version"])
        self.assertEqual((page["section"], page["paragraph"]),
                         (change["section"], change["paragraph"]))
        self.assertCountEqual(page["marks"], change["marks"])

    def test_web_paragraphs_and_search_ignore_line_ending_differences(self):
        self.put("lines",body="甲\r\n乙\r\r\ufeff\r\r丙")
        self.assertEqual(identities(self.call("shelf",query="甲\n乙")),[("doc","lines")])
        item = self.reader("doc","lines")
        self.assertEqual(item["body"],"甲\n乙\n\n\ufeff\n\n丙")
        self.reject((400,), "reading_save", self.owner.token, **reading_change(item,2))
        self.call("reading_save", **reading_change(item,1,[mark(1,"丙")]))

    def test_paragraph_count_matches_the_samples_of_the_phone_clients(self):
        samples = json.loads((Path(__file__).parents[2] / "contracts/formats/mobile-samples.json").read_text(encoding="utf-8"))
        for number, sample in enumerate(s for s in samples["paragraphs"] if s["paragraphs"]):
            with self.subTest(text=sample["text"]):
                self.put(f"sample-{number}",body=sample["text"])
                item = self.reader("doc",f"sample-{number}")
                self.reject((400,), "reading_save", self.owner.token, **reading_change(item,len(sample["paragraphs"])))
                self.call("reading_save", **reading_change(item,len(sample["paragraphs"])-1))

    def test_missing_manuscript_and_old_job_without_title(self):
        me = self.call("capabilities")["member"]
        self.seed_job(me,"summary-only",body=None)
        self.seed_job(me,"empty",body=None,summary=None)
        self.seed_job(me,"blank",body=" \n\t",summary="\r\n")
        with self.owner.workspace.transaction() as db:
            db.execute("DELETE FROM job_titles WHERE job='summary-only'")
        page = self.call("shelf",query="abcdefghijk")
        self.assertEqual(identities(page),[("job","summary-only")])
        self.assertEqual(identities(self.call("shelf")),identities(page))
        result = self.reader("job","summary-only")
        self.assertEqual((result["body"],result["section"],result["summary"]),("","summary",SUMMARY))
        change = reading_change(result,1,[mark(1,"核对","summary")],section="summary")
        receipt = self.call("reading_save",**change)
        self.assert_saved(change,receipt,self.reader("job","summary-only"))

    def test_account_isolation_and_shared_body_preservation(self):
        alice, bob = self.join(), self.join()
        self.put("alice-private", token=alice["token"], body="仅甲可见的合成词")
        shared = self.put("shared", body=BODY)
        self.call("share", id="shared", rev=shared["rev"], scope="member",
                  members=[alice["id"], bob["id"]])
        owner_doc = self.call("read", id="shared")
        owner_reader = self.reader("doc", "shared")

        private = self.reader("doc", "alice-private", alice["token"])
        for token in (bob["token"], self.owner.token):
            with self.subTest(account="bob" if token == bob["token"] else "owner"):
                self.assertEqual(identities(self.shelf(token)), [("doc", "shared")])
                self.assertEqual(identities(self.shelf(token, query="仅甲可见的合成词")), [])
                self.reject(DENIED, "reader", token, kind="doc", id="alice-private")
                self.reject(DENIED, "reading_save", token, **reading_change(private))

        alice_doc = self.reader("doc", "shared", alice["token"])
        bob_doc = self.reader("doc", "shared", bob["token"])
        self.assertEqual(alice_doc["body"], BODY)
        self.assertEqual(bob_doc["body"], BODY)
        alice_change = reading_change(alice_doc, 1, [mark(0, "甲的私人笔记")])
        alice_saved = self.call("reading_save", alice["token"], **alice_change)
        self.assertEqual(self.reader("doc", "shared", bob["token"]), bob_doc)
        bob_change = reading_change(bob_doc, 0, [mark(0, "乙的私人笔记")])
        bob_saved = self.call("reading_save", bob["token"], **bob_change)
        self.assert_saved(alice_change, alice_saved, self.reader("doc", "shared", alice["token"]))
        self.assert_saved(bob_change, bob_saved, self.reader("doc", "shared", bob["token"]))
        self.assertEqual(self.reader("doc", "shared"), owner_reader)
        self.assertEqual(self.call("read", id="shared"), owner_doc)
        self.assertEqual(identities(self.shelf(alice["token"], query="甲的私人笔记")), [])

    def test_archive_removes_doc_from_shelf_and_reader(self):
        member = self.join()
        token = member["token"]
        doc = self.put("archivable")
        share = self.call("share", id="archivable", rev=doc["rev"], scope="member", member=member["id"])
        for credential in (self.owner.token, token):
            self.assertEqual(identities(self.shelf(credential)), [("doc", "archivable")])
        pending = {
            "owner": reading_change(self.reader("doc", "archivable")),
            "member": reading_change(self.reader("doc", "archivable", token)),
        }
        self.call("archive", id="archivable", rev=share["rev"])
        for account, credential in (("owner", self.owner.token), ("member", token)):
            with self.subTest(account=account):
                self.assertEqual(identities(self.shelf(credential)), [])
                self.assertEqual(identities(self.shelf(credential, query="archivable")), [])
                self.reject(DENIED, "reader", credential, kind="doc", id="archivable")
                self.reject(DENIED, "reading_save", credential, **pending[account])

    def test_guest_can_only_read_granted_docs_and_save_personal_notes(self):
        guest = self.join("guest")
        token = guest["token"]
        granted = self.put("granted")
        share = self.call("share", id="granted", rev=granted["rev"], scope="member", member=guest["id"])
        hidden = [("doc", "private"), ("job", "owner-result")]
        self.put("private")
        if self.mode == "team":
            team_doc = self.put("team-only")
            self.call("share", id="team-only", rev=team_doc["rev"], scope="team")
            hidden.append(("doc", "team-only"))
        self.seed_job("owner", "owner-result")
        self.assertEqual(identities(self.shelf(token)), [("doc", "granted")])
        for kind, key in hidden:
            with self.subTest(kind=kind, key=key):
                inaccessible = self.reader(kind, key)
                self.reject(DENIED, "reader", token, kind=kind, id=key)
                self.reject(DENIED, "reading_save", token, **reading_change(inaccessible))

        original = self.reader("doc", "granted")
        guest_doc = self.reader("doc", "granted", token)
        self.assertEqual(guest_doc["body"], BODY)
        change = reading_change(guest_doc, 1, [mark(1, "访客笔记")])
        receipt = self.call("reading_save", token, **change)
        saved = self.reader("doc", "granted", token)
        self.assert_saved(change, receipt, saved)
        self.reject((403,), "put", token, id="granted", title="替换标题",
                    body="替换正文", base=share["rev"], request="guest-overwrite")
        self.assertEqual(self.reader("doc", "granted"), original)

        self.call("share", id="granted", rev=share["rev"], scope="private")
        self.assertEqual(identities(self.shelf(token)), [])
        self.reject(DENIED, "reader", token, kind="doc", id="granted")
        self.reject(DENIED, "reading_save", token, **reading_change(saved, 0, [mark(0, "撤权后")]))
        self.assertEqual(self.reader("doc", "granted")["body"], BODY)

    def test_paired_device_syncs_both_ways_and_loses_access_on_member_revocation(self):
        member = self.join()
        token = member["token"]
        paired = self.call("redeem", self.call("pair", token)["pairing"], label="synthetic-reader")
        device = paired["token"]
        self.assertTrue(self.call("capabilities", device)["paired"])
        self.put("member-doc", token=token)
        self.seed_job(member["id"], "member-result")
        self.assertCountEqual(identities(self.shelf(device)),
                              [("doc", "member-doc"), ("job", "member-result")])

        doc = self.reader("doc", "member-doc", token)
        primary_change = reading_change(doc, 1, [mark(1)])
        primary_saved = self.call("reading_save", token, **primary_change)
        mobile_doc = self.reader("doc", "member-doc", device)
        self.assert_saved(primary_change, primary_saved, mobile_doc)
        device_change = reading_change(mobile_doc, 0, [mark(1, "设备补写同段笔记")])
        device_saved = self.call("reading_save", device, **device_change)
        current = self.reader("doc", "member-doc", token)
        self.assert_saved(device_change, device_saved, current)
        self.reject((409,), "reading_save", token, **primary_change)
        self.assertEqual(self.reader("doc", "member-doc", device), current)
        self.assertEqual(self.reader("job", "member-result", device)["summary"], SUMMARY)

        self.call("revoke", id=member["id"])
        for account, credential in (("primary", token), ("paired", device)):
            with self.subTest(account=account):
                self.reject(DENIED, "shelf", credential, query="", after="", today=0)
                self.reject(DENIED, "reader", credential, kind="doc", id="member-doc")
                self.reject(DENIED, "reading_save", credential, **reading_change(current))

    def test_only_my_done_jobs_and_doc_job_with_same_id_have_separate_state(self):
        member = self.join()
        token = member["token"]
        self.put("same", token=token, title="同 ID 文档")
        transcript = "任务整理稿第一段\r\n \t\r\n任务整理稿第二段\r\n\r\n任务整理稿第三段"
        self.seed_job(member["id"], "same", title="同 ID 任务", body=transcript,
                      summary=SUMMARY.replace("\n", "\r\n"))
        self.seed_job("owner", "foreign-done", body="仅所有者任务可见")
        for state in ("queued", "running", "paused", "failed", "cancelled"):
            self.seed_job(member["id"], state, state=state)
        self.assertCountEqual(identities(self.shelf(token)), [("doc", "same"), ("job", "same")])
        self.assertEqual(identities(self.shelf()), [("job", "foreign-done")])
        self.assertEqual(identities(self.shelf(token, query="仅所有者任务可见")), [])

        doc = self.reader("doc", "same", token)
        job = self.reader("job", "same", token)
        self.assertEqual(doc["body"], BODY)
        self.assertEqual(job["body"], transcript.replace("\r\n", "\n"))
        self.assertEqual(job["summary"], SUMMARY)
        for item in self.shelf(token)["items"]:
            page = doc if item["kind"] == "doc" else job
            for field in ("title", "rev", "updated"):
                self.assertEqual(item[field], page[field])
        self.assertEqual((doc["title"], doc["rev"]), ("同 ID 文档", 1))
        self.assertEqual((job["title"], job["rev"]), ("同 ID 任务", 4))

        for key in ("foreign-done", "queued", "running", "paused", "failed", "cancelled"):
            with self.subTest(job=key):
                self.reject(DENIED, "reader", token, kind="job", id=key)
                self.reject(DENIED, "reading_save", token, **dict(reading_change(job), id=key))
        self.reject(INVALID, "reading_save", token, **reading_change(job, 2, section="summary"))
        self.reject(INVALID, "reading_save", token,
                    **reading_change(job, 0, [mark(2, section="summary")]))
        self.assertEqual(self.reader("job", "same", token), job)
        change = reading_change(job, 1, [mark(1), mark(2), mark(1, "小结批注", "summary")],
                                section="summary")
        receipt = self.call("reading_save", token, **change)
        self.assert_saved(change, receipt, self.reader("job", "same", token))
        self.assertEqual(self.reader("doc", "same", token), doc)
        doc_change = reading_change(doc, 0, [mark(0, "仅文档批注")])
        doc_receipt = self.call("reading_save", token, **doc_change)
        self.assert_saved(doc_change, doc_receipt, self.reader("doc", "same", token))
        self.assert_saved(change, receipt, self.reader("job", "same", token))

    def test_search_paginates_without_dropping_or_repeating_matches(self):
        query = "命中词"
        expected = []
        for index in range(101):
            key = f"doc-{index:03}"
            if index % 2:
                self.put(key, body=f"在正文中查到{query}")
            else:
                self.put(key, title=f"在标题中查到{query}")
            expected.append(("doc", key))
        self.seed_job("owner", "job-title", title=f"任务标题{query}")
        self.seed_job("owner", "job-body", body=f"任务整理稿{query}")
        expected.extend([("job", "job-title"), ("job", "job-body")])
        self.put("unrelated")
        other = self.join()
        self.put("hidden-match", token=other["token"], title=query, body=query)

        for text, matches in (("", expected + [("doc", "unrelated")]), (query, expected)):
            with self.subTest(query=text):
                after = ""
                seen_cursors = set()
                found = []
                while True:
                    page = self.shelf(query=text, after=after)
                    self.assertTrue(page["items"])
                    found.extend(identities(page))
                    self.assertLessEqual(len(found), len(matches))
                    after = page["next"]
                    if after is None:
                        break
                    self.assertNotIn(after, seen_cursors)
                    seen_cursors.add(after)
                self.assertTrue(seen_cursors)
                self.assertCountEqual(found, matches)
        self.assertEqual(self.shelf(query="没有命中的词"), {"items": [], "next": None})

    def test_today_uses_local_midnight_as_an_inclusive_cutoff(self):
        midnight = int(datetime.combine(date.today(), time.min).timestamp())
        for key, timestamp in (("yesterday", midnight - 1), ("midnight", midnight)):
            with patch("packages.foundation.workspace.time.time", return_value=timestamp):
                self.put(key)
            self.seed_job("owner", key, at=timestamp)
        self.assertCountEqual(identities(self.shelf(today=0)),
                              [("doc", "yesterday"), ("job", "yesterday"),
                               ("doc", "midnight"), ("job", "midnight")])
        self.assertCountEqual(identities(self.shelf(today=midnight)),
                              [("doc", "midnight"), ("job", "midnight")])

    def test_stale_content_revision_conflicts_with_current_reading_version(self):
        doc = self.put("edited")
        before = self.reader("doc", "edited")
        self.put("edited", body="合成的新正文\n\n第二段", base=doc["rev"])
        current = self.reader("doc", "edited")
        self.assertGreater(current["rev"], before["rev"])
        change = dict(reading_change(current, 1, [mark(1)]), rev=before["rev"])
        self.reject((409,), "reading_save", self.owner.token, **change)
        self.assertEqual(self.reader("doc", "edited"), current)

    def test_invalid_sections_and_paragraphs_do_not_change_state(self):
        # Two paragraphs after normalizing CRLF and removing empty segments.
        raw_body = "\r\n \t\r\n 首段\r\n同段换行 \r\n \t\r\n\r\n 第二段 \r\n\r\n \t"
        self.put("paragraphs", body=raw_body)
        before = self.reader("doc", "paragraphs")
        self.assertEqual(before["body"], raw_body.replace("\r\n", "\n"))
        change = reading_change(before, 1, [mark(0), mark(1, "第二段有效")])
        receipt = self.call("reading_save", **change)
        saved = self.reader("doc", "paragraphs")
        self.assert_saved(change, receipt, saved)
        for overrides in (
            {"section": "other"},
            {"section": "summary"},
            {"paragraph": -1},
            {"paragraph": 2},
            {"paragraph": "1"},
            {"marks": [mark(0, section="other")]},
            {"marks": [mark(0, section="summary")]},
            {"marks": [mark(-1)]},
            {"marks": [mark(0, "有效"), mark(2, "超出范围")]},
        ):
            with self.subTest(overrides=overrides):
                payload = reading_change(saved, 0, [mark(0, "未保存")])
                payload.update(overrides)
                self.reject(INVALID, "reading_save", self.owner.token, **payload)
                self.assertEqual(self.reader("doc", "paragraphs"), saved)

    def test_mark_count_note_length_and_unique_paragraph(self):
        self.put("many-paragraphs", body="\n\n".join(f"合成段 {i}" for i in range(101)))
        page = self.reader("doc", "many-paragraphs")
        marks = [mark(0, "字" * 2000), *(mark(i) for i in range(1, 100))]
        change = reading_change(page, 99, marks)
        receipt = self.call("reading_save", **change)
        saved = self.reader("doc", "many-paragraphs")
        self.assert_saved(change, receipt, saved)

        for label, invalid in (("count", marks + [mark(100)]), ("length", [mark(0, "字" * 2001)])):
            with self.subTest(limit=label):
                self.reject(INVALID, "reading_save", self.owner.token,
                            **reading_change(saved, 0, invalid))
                self.assertEqual(self.reader("doc", "many-paragraphs"), saved)

        duplicates = reading_change(saved, 0, [mark(0, "先写"), mark(0, "后写")])
        self.reject(INVALID, "reading_save", self.owner.token, **duplicates)
        self.assertEqual(self.reader("doc", "many-paragraphs"), saved)

    def test_attachment_is_only_in_document_read_and_matches_on_device(self):
        attachment = dict(name="示例.txt", data="YWJj",
                          sha256="ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
        self.call("put", id="with-media", title="媒体", body=BODY, request="media",
                  base=0, attachments=[attachment])
        device = self.call("redeem", self.call("pair")["pairing"], label="iPad")
        for token in (self.owner.token, device["token"]):
            self.assertNotIn("attachments", self.reader("doc","with-media",token))
            self.assertEqual(self.call("read",token,id="with-media")["attachments"],[attachment])
        self.call("unpair",id=device["id"])
        self.reject((403,), "read", device["token"], id="with-media")


class TeamReader(ReaderCases, unittest.TestCase):
    mode = "team"


class CloudReader(ReaderCases, unittest.TestCase):
    mode = "cloud"
