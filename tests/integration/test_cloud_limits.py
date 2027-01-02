"""What one Cloud member may store, and who may use which name on the square."""
import base64
from concurrent.futures import Future
import hashlib
from pathlib import Path
import shutil
import sqlite3
import tempfile
import time
import unittest
from unittest.mock import patch
import uuid

from test_cloud_hardening import copy_database
from packages.foundation import automation, nicknames, storage, subscription_flow, subscription_history as history
from packages.foundation.restoration import settle
from packages.foundation.workspace import Problem, Workspace
from servers.service import service


class Cloud(unittest.TestCase):
    mode = "cloud"

    def setUp(self):
        self.root = Path(self.enterContext(tempfile.TemporaryDirectory()))
        self.enterContext(patch.object(automation, "start", return_value=None))
        self.open()
        self.alice, self.bob = self.join(), self.join()

    def open(self):
        self.running = service(self.root / "state", self.mode, initialize=not (self.root / "state").exists())
        self.owner = self.running.__enter__()
        self.addCleanup(self.close)
        self.space = self.owner.workspace

    def close(self):
        if self.running:
            self.running.__exit__(None, None, None)
            self.running = None

    def join(self, role="member"):
        return self.space.call("join", self.owner("invite", role=role)["invitation"], {})

    def call(self, who, op, **data):
        return self.space.call(op, who["token"], data)

    def refused(self, code, reason, action, *args, **data):
        with self.assertRaises(Problem) as caught:
            action(*args, **data)
        self.assertEqual((caught.exception.code, caught.exception.reason), (code, reason))

    def put(self, who, key, body, base=0, **data):
        return self.call(who, "put", id=key, base=base, title=key, body=body, request=f"{key}-{base}-{len(body)}", **data)

    def publish(self, who, name, request="p", **data):
        return self.call(who, "publication_publish", **dict(dict(
            request=request, kind="clip", title="t", text="x", nickname=name, confirm=True), **data))

    def restore(self, backup):
        self.close()
        (self.root / "state/service.sqlite").rename(self.root / "previous.sqlite")
        shutil.copy(backup, self.root / "state/service.sqlite")
        settle(Workspace(self.root / "state/service.sqlite", "cloud"), self.root / "previous.sqlite")
        self.open()

    def backup(self):
        with self.space.transaction():
            return copy_database(self.root / "state/service.sqlite", self.root / "backup.sqlite")


class Storage(Cloud):
    def used(self, who):
        return self.call(who, "storage")["used"]

    def limit(self, size, who=None):
        return self.owner("storage_limit", bytes=size, **({"id": who["id"]} if who else {}))

    def test_total_follows_texts_and_pictures_in_bytes(self):
        self.assertEqual(self.call(self.alice, "storage"), dict(used=0, limit=storage.DEFAULT))
        raw = b"x" * 5000
        picture = dict(name="a.png", data=base64.b64encode(raw).decode(), sha256=hashlib.sha256(raw).hexdigest())
        self.put(self.alice, "d", "文" * 1000, attachments=[picture])
        first = self.used(self.alice)
        self.assertGreater(first, 3000 + 5000)
        self.assertLess(first, 3000 + 5000 + 4 * storage.ROW)
        self.put(self.alice, "d", "文", base=1, attachments=[])
        self.assertLess(self.used(self.alice), first - 7000)
        self.assertEqual(self.used(self.bob), 0)

    def test_every_table_with_contents_of_a_member_is_counted(self):
        # A new table must be added to storage.py, or listed here with the reason why it need not be.
        small = {"trash", "grants", "doc_texts", "doc_links", "report_access", "material_labels", "job_titles", "job_versions", "visits", "meetings",
                 "job_audio", "job_models", "job_budget", "member_models", "relays", "job_relay", "article_tasks",  # one short row per item
                 "members", "member_versions", "account_deletions", "invites", "retired_tokens", "devices", "pairing", "pair_requests",
                 "handoff_refs", "continuity_activities", "feed_rules", "feed_checks", "feed_single", "nicknames", "storage_limits",
                 "public_follows", "public_counting", "public_highlights", "public_suggestions",  # at most 20 suggestions at a time
                 "investment_members", "investment_tracks", "investment_updates", "investment_marks", "investment_materials",
                 "audit",  # written by the service
                 "material_feeds", "material_seen", "read_progress",  # one short row per item
                 "material_log", "research_steps", "research_costs", "research_found", "research_looks",  # only the latest are kept
                 "research_missed",  # one number per task
                 "feed_whole",  # one short row per source
                 "identity", "space", "restores", "legacy_publications", "public_sources", "public_addresses"}  # the owner's
        with self.space.transaction() as c:
            tables = {row[0] for row in c.execute("SELECT name FROM sqlite_master WHERE type='table' AND name NOT LIKE 'sqlite_%'")}
            counted = {row[0][len("stored_"):] for row in c.execute("SELECT name FROM sqlite_master WHERE name LIKE 'stored_%'")}
            self.assertEqual(tables, counted | small)
            self.assertFalse(counted & small)
            # A total must come from the index alone, on every version of SQLite. Texts can be gigabytes.
            for table, total in storage._TOTALS:
                root = c.execute("SELECT rootpage FROM sqlite_master WHERE type='table' AND name=?", (table,)).fetchone()[0]
                steps = c.execute("EXPLAIN " + total, dict(me="x")).fetchall()
                cursors = {step["p1"] for step in steps if step["opcode"] == "OpenRead" and step["p2"] == root}
                self.assertFalse([step for step in steps if step["opcode"] == "Column" and step["p1"] in cursors], table)

    def test_full_member_can_still_read_shrink_archive_and_withdraw(self):
        self.put(self.alice, "d", "x" * 20_000)
        post = self.publish(self.alice, "n")
        self.limit(10_000)
        with self.assertRaises(Problem) as caught:
            self.put(self.alice, "e", "x")
        self.assertEqual((caught.exception.code, caught.exception.reason, caught.exception.detail["limit"]), (413, "storage_limit", 10_000))
        self.refused(404, "not_found", self.call, self.alice, "read", id="e")
        self.refused(413, "storage_limit", self.put, self.alice, "d", "x" * 20_001, 1)
        self.refused(413, "storage_limit", self.publish, self.alice, "n", "again")
        self.assertEqual(self.put(self.alice, "d", "x" * 15_000, 1)["rev"], 2)
        self.assertEqual(self.call(self.alice, "read", id="d")["rev"], 2)
        self.call(self.alice, "archive", id="d", rev=2)
        self.call(self.alice, "publication_withdraw", id=post["id"], confirm=True)
        self.put(self.bob, "b", "x" * 5000)
        self.refused(413, "storage_limit", self.put, self.bob, "c", "x" * 5000)

    def test_repeated_request_is_answered_although_there_is_no_room_left(self):
        first = self.put(self.alice, "d", "x" * 5000)
        self.limit(100, self.alice)
        self.assertEqual(self.put(self.alice, "d", "x" * 5000), first)

    def test_full_member_reads_on_and_shortens_a_little(self):
        self.put(self.alice, "d", "第一段\n\n第二段" + "x" * 20_000)
        self.limit(1000)
        self.assertEqual(self.put(self.alice, "d", "第一段\n\n第二段" + "x" * 19_990, 1)["rev"], 2)
        self.refused(413, "storage_limit", self.put, self.alice, "d", "第一段\n\n第三段" + "x" * 19_990, 2)
        found = self.call(self.alice, "reader", kind="doc", id="d")
        save = dict(kind="doc", id="d", rev=found["rev"], version=found["version"], section="body", paragraph=1, marks=[])
        with patch.object(storage, "PERSONAL", 0):
            self.refused(413, "storage_limit", self.call, self.alice, "reading_save", **save)
        self.call(self.alice, "reading_save", **save)

    def test_removing_paragraphs_with_notes_makes_room(self):
        self.put(self.alice, "d", "\n\n".join(f"段落{i}" for i in range(20)))
        found = self.call(self.alice, "reader", kind="doc", id="d")
        self.call(self.alice, "reading_save", kind="doc", id="d", rev=found["rev"], version=found["version"], section="body", paragraph=0,
                  marks=[dict(section="body", paragraph=i, note="笔记") for i in range(20)])
        self.limit(1000)
        self.assertEqual(self.put(self.alice, "d", "段落0", 1)["rev"], 2)

    def test_topics_can_be_merged_and_taken_back_over_the_limit(self):
        self.put(self.alice, "d", "x" * 5000)
        self.call(self.alice, "personal_patch", target=dict(kind="doc", id="d"), sourceRev=1, baseVersion=0, set=dict(tags=["储能技术"]), remove=[], request=str(uuid.uuid4()))
        self.limit(1000)
        done = self.call(self.alice, "topic_merge", gone="储能技术", into="储能")
        self.assertEqual(len(done["items"]), 1)
        self.assertEqual(self.call(self.alice, "topic_restore", gone="储能技术", into="储能", items=done["items"]), dict(restored=1))

    def test_collection_keeps_the_articles_that_fit(self):
        source = self.call(self.alice, "subscription_save", name="n", kind="info", url="https://e.example.com/feed")
        rows = [dict(title="t", url=f"https://e.example.com/{i}", guid=str(i), published="") for i in range(3)]
        with patch.object(subscription_flow, "_fetch", return_value=rows):
            inbox = self.call(self.alice, "subscription_check", ids=[source["id"]])
        plan = self.call(self.alice, "subscription_plan", version=inbox["version"], selected=[item["id"] for item in inbox["items"]],
                         ignore=[], restore=[], allowAudio=False)["plan"]
        self.call(self.alice, "subscription_confirm", plan=plan)
        with patch.object(subscription_flow, "_fetch", return_value=("标题", "x" * 20_000)):
            self.limit(self.used(self.alice) + 10_000, self.alice)
            self.refused(413, "storage_limit", self.call, self.alice, "subscription_start", plan=plan)
            self.limit(self.used(self.alice) + 60_000, self.alice)
            result = self.call(self.alice, "subscription_start", plan=plan)
        self.assertEqual((len(result["documents"]), len(result["failed"]), result["leftOut"]), (2, 1, 1))

    def test_late_check_leaves_the_reason_beside_the_source(self):
        source = self.call(self.alice, "subscription_save", name="n", kind="info", url="https://e.example.com/feed")
        rows = [dict(title="t" * 300, url=f"https://e.example.com/{i}", guid=str(i), published="") for i in range(20)]
        self.limit(5000)
        with self.space.transaction() as c:
            target = history.check_targets(history.inbox(c, self.alice["id"], self.space), {"ids": [source["id"]]})[0]
        done = Future()
        done.set_result(rows)
        subscription_flow._record_later(self.space, self.alice["token"], self.alice["id"], target, 1, done)
        found = self.call(self.alice, "subscription_inbox")
        self.assertEqual((found["items"], found["sources"][0]["error"]), ([], "storage_limit"))

    def test_work_does_not_start_without_room(self):
        self.put(self.alice, "d", "x" * 5000)
        self.space.enabled = True
        job = self.call(self.alice, "submit", video="a" * 11, request="v")["id"]
        self.limit(1000)
        self.assertTrue(self.space.step(lambda task: self.fail("started")))
        self.assertEqual(self.call(self.alice, "status", id=job)["error"], "storage_limit")
        self.refused(413, "storage_limit", self.call, self.alice, "retry", id=job)
        self.limit(None)
        self.assertEqual(self.call(self.alice, "retry", id=job)["state"], "queued")

    def test_owner_sets_a_common_and_a_personal_limit(self):
        self.assertEqual(self.limit(5000), dict(id="", limit=5000))
        self.assertEqual(self.limit(9000, self.alice), dict(id=self.alice["id"], limit=9000))
        self.assertEqual([self.call(who, "storage")["limit"] for who in (self.alice, self.bob)], [9000, 5000])
        self.assertIsNone(self.owner("storage")["limit"])
        self.put(self.bob, "b", "x" * 100)
        people = self.owner("members")
        rows = {row["id"]: row for row in people["items"]}
        self.assertEqual((people["storageLimit"], rows[self.alice["id"]]["storageLimit"], rows["owner"]["storageLimit"]), (5000, 9000, None))
        self.assertEqual(rows[self.bob["id"]]["stored"], self.used(self.bob))
        self.limit(None, self.alice)
        self.limit(None)
        self.assertEqual(self.call(self.alice, "storage")["limit"], storage.DEFAULT)
        self.owner("put", id="o", base=0, title="t", body="x", request="r")
        self.assertIn("storage_limit", [event["action"] for event in self.owner("audit")["events"]])

    def test_only_the_owner_changes_limits(self):
        self.refused(403, "owner_only", self.call, self.alice, "storage_limit", id=self.alice["id"], bytes=1 << 40)
        guest = self.join("guest")
        self.refused(403, "read_only", self.call, guest, "storage")
        phone = self.space.call("redeem", self.call(self.alice, "pair")["pairing"], dict(label="p"))
        self.refused(403, "primary_only", self.call, phone, "storage")
        self.refused(404, "unknown_member", self.owner, "storage_limit", id="owner", bytes=1)
        self.refused(404, "unknown_member", self.owner, "storage_limit", id="nobody", bytes=1)
        for size in (-1, True, 1.5, "1", storage.MOST + 1):
            self.refused(400, "invalid_request", self.owner, "storage_limit", bytes=size)
        self.limit(1000, self.alice)
        self.refused(413, "storage_limit", self.call, phone, "put", id="d", base=0, title="t", body="x" * 1000, request="r")

    def test_subscriptions_stop_at_the_limit(self):
        source = self.call(self.alice, "subscription_save", name="n", kind="info", url="https://e.example.com/feed")
        rows = [dict(title="t" * 300, url=f"https://e.example.com/{i}", guid=str(i), published="") for i in range(20)]
        self.limit(5000, self.alice)
        with patch.object(subscription_flow, "_fetch", return_value=rows):
            self.refused(413, "storage_limit", self.call, self.alice, "subscription_check", ids=[source["id"]])
            self.assertEqual(self.call(self.alice, "subscription_inbox")["items"], [])
            self.limit(None, self.alice)
            self.assertEqual(len(self.call(self.alice, "subscription_check", ids=[source["id"]])["items"]), 20)
        inbox = self.call(self.alice, "subscription_inbox")
        self.call(self.alice, "subscription_schedule", ids=[source["id"]], revisions=[0], interval=60, autoCollect=False)
        plan = self.call(self.alice, "subscription_plan", version=self.call(self.alice, "subscription_inbox")["version"],
                         selected=[inbox["items"][0]["id"]], ignore=[], restore=[], allowAudio=False)["plan"]
        self.call(self.alice, "subscription_confirm", plan=plan)
        self.limit(1, self.alice)
        with patch.object(subscription_flow, "_fetch", side_effect=AssertionError("fetched")), \
                patch.object(automation, "_fetch", side_effect=AssertionError("fetched")):
            self.refused(413, "storage_limit", self.call, self.alice, "subscription_start", plan=plan)
            now = int(time.time()) + 10
            self.assertTrue(automation.tick(self.space, clock=lambda: now))
            self.assertFalse(automation.tick(self.space, clock=lambda: now))
        found = self.call(self.alice, "subscription_inbox")["sources"][0]
        self.assertEqual((found["lastRun"], found["nextCheck"]), ("storage_limit", now + 3600))

    def test_limits_survive_an_older_backup(self):
        self.limit(7000, self.bob)
        backup = self.backup()
        self.limit(5000)
        self.limit(6000, self.alice)
        self.limit(None, self.bob)
        self.restore(backup)
        self.assertEqual([self.call(who, "storage")["limit"] for who in (self.alice, self.bob)], [6000, 5000])


class Team(Cloud):
    mode = "team"

    def test_team_has_no_limits(self):
        self.refused(403, "cloud_only", self.owner, "storage_limit", bytes=1)
        self.refused(403, "cloud_only", self.call, self.alice, "storage")
        self.put(self.alice, "d", "x")
        people = self.owner("members")
        self.assertNotIn("storageLimit", people)
        self.assertFalse({"stored", "storageLimit", "names"} & set(people["items"][0]))
        self.assertFalse(self.owner("capabilities")["memberStorage"])


class Names(Cloud):
    def test_name_belongs_to_its_first_user(self):
        self.assertEqual(self.publish(self.alice, " Harvey\u200b ")["nickname"], "Harvey")
        self.publish(self.alice, "HARVEY", "second")
        for index, name in enumerate(("Harvey", "harvey", "Har vey", "Harvey.", "Harvey🦊", "Ｈａｒｖｅｙ", "Hаrvеy", "Hárvey", "Harvey\u202e", "H\u3164arvey", "Harvey\U000e0100", "Har\u180bvey", "Har\u0591vey")):
            self.refused(400, "nickname_taken", self.publish, self.bob, name, f"b{index}")
        self.publish(self.bob, "Harvey2")
        self.publish(self.bob, "小云", "x1")
        self.refused(400, "nickname_taken", self.publish, self.alice, "小\u3000云", "x1")

    def test_name_stays_taken_after_withdrawal_and_removal(self):
        post = self.publish(self.alice, "小云")
        self.call(self.alice, "publication_withdraw", id=post["id"], confirm=True)
        self.refused(400, "nickname_taken", self.publish, self.bob, "小云")
        self.owner("revoke", id=self.alice["id"])
        self.refused(400, "nickname_taken", self.publish, self.bob, "小云")

    def test_names_of_the_service_are_for_the_owner(self):
        for index, name in enumerate(("管理员", "Spark 官方", "Admin", "аdmin", "Spark", "0wner", "客服 01", "Spark 团队", "Spark团队", "Admin1", "SparkAdmin 01", "SparkOfficial助手", "AdminTeam", "Adm1n 团队", "管理\U000e0100员", "Ѕраrk Cloud 小助手")):
            self.refused(400, "nickname_reserved", self.publish, self.alice, name, str(index))
        self.publish(self.owner_as_member(), "管理员")
        self.publish(self.alice, "Badminton 爱好者")
        self.publish(self.alice, "Sparky", "sparky")

    def owner_as_member(self):
        return dict(token=self.owner.token)

    def test_retry_of_a_post_from_before_names_were_cleaned(self):
        post = self.publish(self.alice, "小云 甲")
        with self.space.transaction() as c:
            c.execute("UPDATE publications SET nickname='小云  甲'")
        self.assertEqual(self.publish(self.alice, "小云  甲")["id"], post["id"])

    def test_unseen_names_and_collections_are_refused(self):
        for name in ("\u200b", "\u3164", "\u2800", "\u200d"):
            self.refused(400, "nickname_invalid", self.publish, self.alice, name)
        for index in range(nicknames.KEPT):
            self.publish(self.alice, f"名字{index}", str(index))
        self.refused(400, "nickname_limit", self.publish, self.alice, "又一个", "more")
        self.publish(self.alice, "名字0", "old")
        self.publish(self.bob, "又一个")

    def test_failed_post_does_not_take_the_name(self):
        self.refused(404, "not_found", self.publish, self.alice, "小云", source=dict(id="missing", rev=1))
        self.publish(self.bob, "小云")

    def test_retry_of_a_post_is_answered_after_the_name_went_to_somebody_else(self):
        post = self.publish(self.alice, "小云")
        self.owner("nickname_assign", name="小 云", id=self.bob["id"], confirm=True)
        self.assertEqual(self.publish(self.alice, "小云"), post)
        self.refused(400, "nickname_taken", self.publish, self.alice, "小云", "next")
        self.publish(self.bob, "小云")
        rows = {row["id"]: row["names"] for row in self.owner("members")["items"]}
        self.assertEqual((rows[self.alice["id"]], rows[self.bob["id"]]), ([], ["小 云"]))

    def test_only_the_owner_assigns_names(self):
        guest = self.join("guest")
        self.refused(403, "owner_only", self.call, self.alice, "nickname_assign", name="n", id=self.alice["id"], confirm=True)
        self.refused(404, "unknown_member", self.owner, "nickname_assign", name="n", id=guest["id"], confirm=True)
        self.refused(400, "nickname_invalid", self.owner, "nickname_assign", name="\u200b", id=self.bob["id"], confirm=True)
        self.refused(400, "invalid_request", self.owner, "nickname_assign", name="n", id=self.bob["id"])

    def test_only_the_owner_sees_who_posted(self):
        post = self.publish(self.alice, "小云")
        self.assertEqual([row["author"] for row in self.owner("publication_list")["items"]], [self.alice["id"]])
        for who in (self.alice, self.bob):
            self.assertNotIn("author", self.call(who, "publication_list")["items"][0])
        self.assertNotIn("author", self.call(self.alice, "publication_history")["items"][0])
        self.owner("publication_hide", id=post["id"], hidden=True, confirm=True)
        self.assertEqual(self.owner("publication_list", hidden=True)["items"][0]["author"], self.alice["id"])

    def test_only_the_owner_sees_who_wrote_beside_an_article(self):
        source = self.owner("public_source_save", name="n", kind="info", url="https://e.example.com/feed", about="")
        with self.space.transaction() as c:
            history.record_check(c, dict(id=source["id"], checked=0), [
                dict(title="t", url="https://e.example.com/1", guid="1", published="")], 1)
        body = "链接: https://e.example.com/1\n\na\n\nb"
        self.put(self.alice, "a", body)
        self.put(self.bob, "b", body)
        self.owner("put", id="o", base=0, title="t", body=body, request="r")
        self.publish(self.alice, "小云", kind="annotation", anchor=dict(kind="doc", id="a", rev=1, paragraph=1))
        self.assertEqual(self.owner("public_marks", kind="doc", id="o")["notes"][0]["author"], self.alice["id"])
        for who, key in ((self.alice, "a"), (self.bob, "b")):
            self.assertNotIn("author", self.call(who, "public_marks", kind="doc", id=key)["notes"][0])

    def test_names_used_before_this_version_go_to_the_first_author(self):
        self.publish(self.alice, "小云")
        self.publish(self.bob, "别名")
        self.close()
        with sqlite3.connect(self.root / "state/service.sqlite") as c:
            c.execute("DROP TABLE nicknames")
            c.execute("UPDATE publications SET nickname='小云'")
            c.execute("INSERT INTO publications(id,author,request,kind,title,text,nickname,created) VALUES('x',?,'x','clip','t','x','管理员',1)", (self.alice["id"],))
        c.close()
        self.open()
        self.publish(self.alice, "小云", "next")
        self.refused(400, "nickname_taken", self.publish, self.bob, "小云", "next")
        self.refused(400, "nickname_reserved", self.publish, self.alice, "管理员", "official")
        self.publish(self.owner_as_member(), "管理员")

    def test_names_survive_an_older_backup(self):
        self.publish(self.alice, "小云")
        backup = self.backup()
        self.owner("nickname_assign", name="小云", id=self.bob["id"], confirm=True)
        self.publish(self.alice, "新名字", "new")
        self.publish(self.alice, "另一个", "other")
        self.owner("nickname_assign", name="另一个", id=self.join()["id"], confirm=True)
        self.restore(backup)
        self.refused(400, "nickname_taken", self.publish, self.alice, "小云", "x")
        self.refused(400, "nickname_taken", self.publish, self.bob, "新名字", "x")
        # Its holder is not in the backup. The name must not go back to the member who lost it.
        self.refused(400, "nickname_taken", self.publish, self.alice, "另一个", "x")


if __name__ == "__main__":
    unittest.main()
