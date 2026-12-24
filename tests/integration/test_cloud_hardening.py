"""Hostile input, one member against the others, and what an old backup may bring back."""
from contextlib import closing
import http.client
import json
from pathlib import Path
import shutil
import sqlite3
import tempfile
import threading
import time
import unittest
from unittest.mock import patch

from packages.foundation import (automation, article_text, public_marks, subscription_fetch as fetch, subscription_flow,
                                 subscription_history as history, workspace)
from packages.foundation.public_text import prepare
from packages.foundation.restoration import settle
from packages.foundation.workspace import Problem, Workspace, fingerprint
from servers import service as server
from servers.service import listener, service

START = automation.start


def copy_database(source, target):
    """The newest changes of a running service lie in a second file, so copying the first one is not enough."""
    with closing(sqlite3.connect(source)) as old, closing(sqlite3.connect(target)) as new:
        old.backup(new)
        new.execute("PRAGMA journal_mode=DELETE")
    return target


class Hardening(unittest.TestCase):
    def setUp(self):
        # The YouTube scheduler may still look into the database for a moment when a test ends.
        self.root = Path(self.enterContext(tempfile.TemporaryDirectory(ignore_cleanup_errors=True)))
        self.enterContext(patch.object(automation, "start", return_value=None))
        self.open()
        self.alice, self.bob = self.join(), self.join()

    def open(self):
        self.running = service(self.root / "state", "cloud", initialize=not (self.root / "state").exists())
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

    def put(self, who, key, body, base=0):
        return self.call(who, "put", id=key, base=base, title=key, body=body, request=f"{key}-{base}")

    # Hostile text

    def test_heading_followed_by_many_spaces_is_answered_at_once(self):
        # One pattern used to divide the spaces in every possible way and froze the whole service.
        started = time.monotonic()
        for text in ("## 读后感" + " " * 100_000 + "x", "正文\n读后感" + "\t" * 100_000 + "x"):
            try:
                prepare("t", text)
            except Problem as problem:
                self.assertEqual(problem.reason, "private_notes_unresolved")
        self.assertLess(time.monotonic() - started, 5)
        for heading in ("## 读后感", "## 以前的划线  ：  ##  ", "## 读后感: "):
            self.assertEqual(prepare("t", f"正文\n\n{heading}\n\n私人")["text"], "正文")

    def test_text_with_too_many_paragraphs_is_not_compared(self):
        source = self.owner("public_source_save", name="n", kind="info", url="https://e.example.com/feed", about="")
        with self.space.transaction() as c:
            history.record_check(c, dict(id=source["id"], checked=0), [
                dict(title="t", url="https://e.example.com/1", guid="1", published="")], 1)
        header = "链接: https://e.example.com/1\n\n"
        self.put(self.alice, "short", header + "a\n\nb")
        self.assertTrue(self.call(self.alice, "public_marks", kind="doc", id="short")["listed"])
        self.call(self.alice, "public_count", kind="doc", id="short", count=True)
        with patch.object(public_marks, "digest", side_effect=AssertionError("compared")):
            self.put(self.alice, "short", header + "a\n\n" * (public_marks.MAX_PARAGRAPHS + 1), base=1)
            self.assertFalse(self.call(self.alice, "public_marks", kind="doc", id="short")["listed"])

    def test_deeply_nested_page_is_read_once_per_element(self):
        # Every level used to be searched again: two megabytes took most of a minute.
        for tag in ("aside", "blockquote"):
            with patch.object(article_text, "_walk", wraps=article_text._walk) as walk:
                article_text.article(f"<{tag}>" * 390 + "<a>x</a>" * 200)
            self.assertLess(walk.call_count, 60)

    def test_review_list_continues_on_the_next_page_when_sources_are_long(self):
        self.put(self.alice, "long", "a\n\n" * 1000)
        source = dict(kind="doc", id="long", rev=1, section="body", paragraph=0, quote="a")
        for index in range(5):
            self.call(self.alice, "review_save", target=dict(kind="session", id=f"s{index}"), baseVersion=0,
                      request=f"r{index}", sources=[source], content=dict(title=f"s{index}", messages=[]))
        with patch("packages.foundation.continuity._REVIEW_TEXT", 3500):
            found, after, sizes = [], "", []
            while True:
                page = self.call(self.alice, "continuity_list", type="review", after=after)
                sizes.append(len(page["items"]))
                found += [item["target"]["id"] for item in page["items"]]
                after = page["next"]
                if not after:
                    break
        self.assertEqual(sorted(found), [f"s{index}" for index in range(5)])
        self.assertLess(max(sizes), 5)

    # Feeds

    def test_feed_cannot_grow_without_limit(self):
        entries = [f"<item><title>{i}</title><link>https://e.example.com/{i}</link>"
                   f"<pubDate>2026-01-0{1 + i // 5}</pubDate></item>" for i in range(30)]
        for order, expected in ((entries, "25"), (entries[::-1], "29")):
            feed = "<rss><channel>" + "".join(order) + "</channel></rss>"
            with patch.object(fetch, "_ENTRIES", 5), patch.object(fetch, "_fetch", return_value=("https://e.example.com/", {}, feed.encode())):
                rows = fetch.discover("https://e.example.com/")
            self.assertEqual((len(rows), rows[0]["title"]), (5, expected))
        with patch.object(history, "ITEMS_KEPT", 7), self.space.transaction() as c:
            for start in range(0, 20, 5):
                history.record_check(c, dict(id="s", checked=0), [
                    dict(title="t", url=f"https://e.example.com/{i}", published="") for i in range(start, start + 5)], 1)
            kept = [row["url"].rsplit("/")[-1] for row in c.execute("SELECT url FROM feed_items ORDER BY rowid")]
        self.assertEqual(kept, [str(i) for i in range(13, 20)])

    def test_busy_connections_are_awaited(self):
        release = threading.Event()

        def download(url, *_):
            release.wait(5)
            return url, {}, b"ok"
        with patch.object(fetch, "_SLOTS", threading.BoundedSemaphore(1)), patch.object(fetch, "_download", download):
            results = []
            workers = [threading.Thread(target=lambda: results.append(fetch._fetch("https://e.example.com/")[2])) for _ in range(3)]
            for worker in workers:
                worker.start()
            time.sleep(0.1)
            release.set()
            for worker in workers:
                worker.join()
        self.assertEqual(results, [b"ok"] * 3)

    def test_one_member_cannot_take_every_connection(self):
        active, peak, lock = [0], [0], threading.Lock()

        def discover(url):
            with lock:
                active[0] += 1
                peak[0] = max(peak[0], active[0])
            time.sleep(0.02)
            with lock:
                active[0] -= 1
            return []
        ids = [self.call(self.alice, "subscription_save", name="n", kind="info", url=f"https://e.example.com/{i}")["id"] for i in range(24)]
        with patch.object(fetch, "discover", discover):
            workers = [threading.Thread(target=self.call, args=(self.alice, "subscription_check"), kwargs=dict(ids=ids[i:i + 6]))
                       for i in range(0, 24, 6)]
            for worker in workers:
                worker.start()
            for worker in workers:
                worker.join()
        self.assertLessEqual(peak[0], subscription_flow.MEMBER_CHECKS)

    def test_repeated_start_waits_instead_of_fetching_twice(self):
        inbox = self.call(self.alice, "subscription_clip", urls=["https://e.example.com/a"])
        plan = self.call(self.alice, "subscription_plan", version=inbox["version"], selected=[inbox["items"][0]["id"]],
                         ignore=[], restore=[], allowAudio=False)["plan"]
        self.call(self.alice, "subscription_confirm", plan=plan)
        fetched, results = [], []

        def article(url):
            fetched.append(url)
            time.sleep(0.2)
            return "标题", "正文"
        with patch.object(fetch, "article", article):
            workers = [threading.Thread(target=lambda: results.append(self.call(self.alice, "subscription_start", plan=plan))) for _ in range(3)]
            for worker in workers:
                worker.start()
            for worker in workers:
                worker.join()
        self.assertEqual(len(fetched), 1)
        self.assertEqual(results[0], results[1])
        self.assertEqual(results[1], results[2])

    def test_members_take_turns_in_scheduled_checks(self):
        for who, count in ((self.alice, 3), (self.bob, 1)):
            for index in range(count):
                source = self.call(who, "subscription_save", name="n", kind="info", url=f"https://e.example.com/{who['id']}/{index}")
                self.call(who, "subscription_schedule", ids=[source["id"]], revisions=[0], interval=60, autoCollect=False)
        with self.space.transaction() as c:
            c.execute("UPDATE feed_rules SET due=1 WHERE source IN (SELECT id FROM subscription_sources WHERE owner=?)", (self.alice["id"],))
        order, served = [], {}
        with patch.object(fetch, "discover", lambda url: order.append(url.split("/")[-2]) or []):
            while automation.tick(self.space, clock=lambda: time.time() + 1, served=served):
                pass
        self.assertEqual(len(order), 4)
        self.assertIn(self.bob["id"], order[:2])

    def test_silence_for_youtube_does_not_delay_other_sources(self):
        for url in ("https://www.youtube.com/@a", "https://e.example.com/b"):
            source = self.call(self.alice, "subscription_save", name="n", kind="podcast", url=url)
            self.call(self.alice, "subscription_schedule", ids=[source["id"]], revisions=[0], interval=60, autoCollect=False)
        self.owner("public_source_save", name="n", kind="podcast", url="https://m.youtube.com/@c", about="")
        silence, stop, other = threading.Event(), threading.Event(), threading.Event()

        def discover(url):
            if "youtube" in url:
                silence.wait(10)
            else:
                other.set()
            return []
        with patch.object(fetch, "discover", discover):
            thread = START(self.space, stop)
            self.assertTrue(other.wait(5))
            stop.set()
            silence.set()
            thread.join(10)
        self.assertFalse(thread.is_alive())

    def test_one_member_cannot_hold_up_the_others(self):
        order = []

        def request(who):
            with self.space.transaction(who["token"]):
                order.append(who["id"])
        for who in (self.alice, self.bob):
            self.call(who, "capabilities")
        with self.space.transaction():
            workers = [threading.Thread(target=request, args=(who,)) for who in [self.alice] * 10 + [self.bob]]
            for worker in workers:
                worker.start()
                time.sleep(0.02)
        for worker in workers:
            worker.join()
        self.assertLess(order.index(self.bob["id"]), 3)
        with patch.object(workspace, "TURN_WAIT", 0.05), self.space.transaction():
            self.refused_busy()
        self.assertEqual(self.call(self.bob, "capabilities")["member"], self.bob["id"])
        self.assertEqual((self.space.turns.free, len(self.space.turns.waiting)), (1, 0))

    def refused_busy(self):
        failures = []

        def attempt():
            try:
                self.put(self.alice, "busy", "正文")
            except sqlite3.OperationalError as problem:
                failures.append(str(problem))
        worker = threading.Thread(target=attempt)
        worker.start()
        worker.join()
        self.assertEqual(failures, ["busy"])

    # Limits of the server itself

    def test_long_requests_need_a_known_credential(self):
        with listener(self.space, 0) as running:
            thread = threading.Thread(target=running.serve_forever)
            thread.start()
            self.addCleanup(thread.join)
            self.addCleanup(running.shutdown)

            def post(token, body):
                connection = http.client.HTTPConnection("127.0.0.1", running.server_address[1], timeout=10)
                connection.request("POST", "/v1/capabilities", body, {"Content-Type": "application/json", "Authorization": "Bearer " + token})
                response = connection.getresponse()
                result = response.status, json.loads(response.read())
                connection.close()
                return result
            long = b"[" + b"[]," * server.UNKNOWN + b"[]]"
            with patch.object(server, "memory", side_effect=AssertionError("parsed")):
                self.assertEqual(post("unknown", long), (403, {"error": "access_denied"}))
            self.assertEqual(post(self.alice["token"], long)[0], 400)
            self.assertEqual(post("unknown", b"{}"), (403, {"error": "access_denied"}))

    def test_full_disk_stops_new_content_but_not_withdrawals(self):
        self.put(self.alice, "d", "x")
        post = self.call(self.alice, "publication_publish", request="p", kind="clip", title="t", text="x", nickname="n", confirm=True)
        with patch.object(workspace.shutil, "disk_usage", return_value=shutil._ntuple_diskusage(10, 9, 1)):
            self.refused(507, "storage_full", self.put, self.alice, "e", "x")
            self.assertEqual(self.call(self.alice, "read", id="d")["body"], "x")
            self.call(self.alice, "publication_withdraw", id=post["id"], confirm=True)
            self.owner("revoke", id=self.bob["id"])

    # Access and privacy

    def test_device_label_cannot_hide_characters(self):
        code = self.call(self.alice, "pair", confirm=True)["pairing"]
        self.space.call("redeem", code, dict(label="iPhone\u202e\n\u200b 甲"))
        self.assertEqual(self.call(self.alice, "devices")["requests"][0]["label"], "iPhone 甲")
        code = self.call(self.alice, "pair")["pairing"]
        self.refused(400, "invalid_request", self.space.call, "redeem", code, dict(label="\u200b\u202e"))

    def test_owner_cannot_see_who_reads_the_square(self):
        for op in ("publication_list", "publication_history"):
            self.call(self.alice, op)
        self.assertFalse([e for e in self.owner("audit")["events"] if e["action"].startswith("publication")])

    def test_restored_backup_keeps_later_withdrawals(self):
        guest = self.join("guest")
        self.put(self.alice, "ended", "x")
        self.put(self.alice, "kept", "x")
        for key in ("ended", "kept"):
            self.call(self.alice, "share", id=key, rev=1, scope="member", members=[guest["id"]], seconds=3600)
        posts = [self.call(self.alice, "publication_publish", request=f"p{i}", kind="clip", title=f"t{i}", text="x",
                           nickname="n", confirm=True)["id"] for i in range(3)]
        lost, phone = (self.space.call("redeem", self.call(self.alice, "pair")["pairing"], dict(label="p")) for _ in range(2))
        unused = self.owner("invite", role="member")["invitation"]
        target = dict(kind="doc", id="kept")
        self.assertNotIn("restored", self.call(self.alice, "personal_get", target=target))
        with self.space.transaction() as c:
            backup = self.root / "backup.sqlite"
            copy_database(self.root / "state/service.sqlite", backup)

        self.space.call("join", unused, {})
        self.call(self.alice, "share", id="ended", rev=2, scope="private")
        self.call(self.alice, "publication_withdraw", id=posts[0], confirm=True)
        self.owner("publication_hide", id=posts[1], hidden=True, confirm=True)
        self.call(self.alice, "unpair", id=lost["id"])
        # Rotating would also drop the paired phone, so bob does that part.
        replacement = "z" * 43
        self.call(self.bob, "rotate", next=replacement)
        carol = self.join()
        self.close()
        (self.root / "state/service.sqlite").rename(self.root / "previous.sqlite")
        shutil.copy(backup, self.root / "state/service.sqlite")
        result = settle(Workspace(self.root / "state/service.sqlite", "cloud"), self.root / "previous.sqlite")
        self.assertEqual(result, dict(same=True, removed=0))

        self.open()
        # Clients learn from this that what they synced since the backup is missing.
        self.assertEqual(len(self.call(self.alice, "personal_get", target=target)["restored"]), 32)
        self.refused(403, "access_denied", self.call, self.bob, "capabilities")
        self.assertEqual(self.space.call("capabilities", replacement, {})["member"], self.bob["id"])
        self.refused(403, "access_denied", self.call, lost, "capabilities")
        self.assertTrue(self.call(phone, "capabilities")["paired"])
        self.refused(403, "invalid_invitation", self.space.call, "join", unused, {})
        self.refused(404, "not_found", self.call, guest, "read", id="ended")
        self.assertEqual(self.call(guest, "read", id="kept")["body"], "x")
        self.assertEqual([item["title"] for item in self.owner("publication_list")["items"]], ["t2"])
        # Carol joined after the backup, so she is not part of it.
        self.refused(403, "access_denied", self.call, carol, "capabilities")

    def test_restored_report_stays_closed_after_a_later_withdrawal(self):
        self.put(self.bob, "source", "原文")
        rev = self.call(self.bob, "share", id="source", rev=1, scope="member", members=[self.alice["id"]], seconds=3600)["rev"]
        self.call(self.alice, "report_save", id="report", base=0, title="报告", body="结论。[1]", request="report",
                  sources=[dict(kind="doc", id="source", rev=rev, section="body", paragraph=0, quote="原文")])
        with self.space.transaction():
            backup = self.root / "backup.sqlite"
            copy_database(self.root / "state/service.sqlite", backup)
        self.call(self.bob, "share", id="source", rev=rev, scope="private")
        self.refused(404, "not_found", self.call, self.alice, "read", id="report")
        self.close()
        (self.root / "state/service.sqlite").rename(self.root / "previous.sqlite")
        shutil.copy(backup, self.root / "state/service.sqlite")
        settle(Workspace(self.root / "state/service.sqlite", "cloud"), self.root / "previous.sqlite")
        self.open()
        for op, data in (("read", dict(id="report")), ("report_get", dict(id="report")),
                         ("reader", dict(kind="doc", id="report"))):
            self.refused(404, "not_found", self.call, self.alice, op, **data)

    def test_removed_member_stays_removed_and_other_workspaces_are_left_alone(self):
        self.close()
        state = self.root / "state/service.sqlite"
        shutil.copy(state, self.root / "backup.sqlite")
        self.open()
        self.owner("revoke", id=self.bob["id"])
        self.close()
        state.rename(self.root / "previous.sqlite")
        shutil.copy(self.root / "backup.sqlite", state)
        self.assertEqual(settle(Workspace(state, "cloud"), self.root / "previous.sqlite"), dict(same=True, removed=1))
        self.open()
        self.refused(403, "access_denied", self.call, self.bob, "capabilities")
        self.close()
        with service(self.root / "other", "cloud", initialize=True):
            pass
        self.assertEqual(settle(Workspace(state, "cloud"), self.root / "other/service.sqlite"), dict(same=False, removed=0))


if __name__ == "__main__":
    unittest.main()
