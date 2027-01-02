"""Many members at once: reading goes on beside a write, one member leaves room for the others, and lists stay cheap."""
from pathlib import Path
import sqlite3
import subprocess
import sys
import tempfile
import threading
import time
import unittest
from unittest.mock import patch

from packages.foundation import library, reading, subscription_history as history, workspace
from packages.foundation.turns import Turns
from packages.foundation.workspace import Workspace, fingerprint

PROJECT = Path(__file__).resolve().parents[2]
OWNER = "o" * 43


class Load(unittest.TestCase):
    def setUp(self):
        self.path = Path(self.enterContext(tempfile.TemporaryDirectory())) / "service.sqlite"
        self.space = Workspace(self.path, "cloud", OWNER)
        self.alice, self.bob = self.join(), self.join()

    def join(self, role="member"):
        return self.space.call("join", self.space.call("invite", OWNER, dict(role=role))["invitation"], {})

    def call(self, who, op, **data):
        return self.space.call(op, who["token"], data)

    def put(self, who, key, body, base=0):
        return self.call(who, "put", id=key, base=base, title=key, body=body, request=f"{key}-{base}")

    def test_reading_goes_on_while_somebody_writes(self):
        self.put(self.alice, "a", "正文")
        with patch.object(workspace, "TURN_WAIT", 0.05), self.space.transaction() as c:
            c.execute("UPDATE docs SET title='尚未保存' WHERE id='a'")
            self.assertEqual([item["title"] for item in self.call(self.alice, "shelf")["items"]], ["a"])
            self.assertEqual(self.call(self.alice, "reader", kind="doc", id="a")["title"], "a")
            self.assertEqual(self.call(self.alice, "subscription_inbox")["items"], [])
            self.assertEqual(self.call(self.bob, "shelf")["items"], [])
        self.assertEqual(self.call(self.alice, "reader", kind="doc", id="a")["title"], "尚未保存")

    def test_a_withdrawal_counts_for_the_next_reading_request(self):
        self.put(self.alice, "a", "正文")
        self.call(self.alice, "share", id="a", rev=1, scope="member", member=self.bob["id"])
        self.assertEqual(self.call(self.bob, "reader", kind="doc", id="a")["title"], "a")
        self.call(self.alice, "share", id="a", rev=2, scope="private")
        with self.assertRaises(workspace.Problem):
            self.call(self.bob, "reader", kind="doc", id="a")
        self.assertEqual(self.call(self.bob, "shelf")["items"], [])

    def test_a_request_that_reads_still_records_what_has_ended(self):
        guest = self.join("guest")
        with self.space.transaction() as c:
            c.execute("UPDATE members SET expires=? WHERE id=?", (int(time.time()) - 1, guest["id"]))
        self.call(self.alice, "capabilities")
        with self.space.transaction() as c:
            self.assertTrue(c.execute("SELECT 1 FROM audit WHERE action='guest_expired' AND actor=?", (guest["id"],)).fetchone())
            self.assertFalse(self.space.overdue(c, int(time.time())))

    def test_requests_named_as_reading_write_nothing_by_themselves(self):
        writing = {"put", "submit", "share", "archive", "restore", "reading_save", "personal_patch", "mark_read", "visit", "label", "report_save",
                   "review_save", "review_delete", "handoff_issue", "cancel", "retry", "rotate", "invite", "join", "pair", "redeem"}
        self.assertLessEqual(workspace.QUICK, workspace.READING)
        self.assertFalse(workspace.READING & (writing | workspace.GROWING | workspace.AUDITED_MEMBERSHIP))
        # One that writes after all is answered in the usual way.
        with patch.object(workspace, "READING", workspace.READING | {"label"}):
            self.put(self.alice, "a", "正文")
            self.assertEqual(self.call(self.alice, "label", id="a", category="论文", source="")["category"], "论文")

    def test_devices_and_unknown_credentials_share_a_turn(self):
        pairing = self.call(self.alice, "pair")["pairing"]
        phone = self.space.call("redeem", pairing, dict(label="手机"))["token"]
        self.space.callers.clear()
        self.assertEqual(self.space.caller(phone), self.alice["id"])
        self.assertEqual(self.space.caller("x" * 43), self.space.caller("y" * 43))
        unknown = self.space.caller("x" * 43)
        self.assertNotIn(unknown, (None, self.alice["id"]))
        # Invented codes must not hold up those who come with a real one.
        invitation = self.space.call("invite", OWNER, dict(role="member"))["invitation"]
        waiting = self.call(self.alice, "pair", confirm=True)["pairing"]
        names = {self.space.caller(code) for code in (invitation, waiting)}
        self.assertEqual(len(names - {unknown}), 2)
        self.space.call("join", invitation, {})
        self.assertEqual(self.space.caller(invitation), unknown)

    def test_the_log_is_shortened_while_somebody_always_reads(self):
        done = threading.Event()

        def read(who):
            while not done.is_set():
                with self.space.reading(who["token"]) as c:
                    c.execute("SELECT count(*) FROM docs").fetchone()
                    time.sleep(0.02)
        readers = [threading.Thread(target=read, args=(who,)) for who in (self.alice, self.bob)]
        with patch.object(workspace, "LOG_LIMIT", 200_000), patch.object(workspace, "LOG_PAUSE", 0), self.space.kept_open():
            for reader in readers:
                reader.start()
            try:
                for turn in range(30):
                    self.put(self.alice, f"d{turn}", "正文" * 20_000)
                size = Path(f"{self.path}-wal").stat().st_size
            finally:
                done.set()
                for reader in readers:
                    reader.join()
        self.assertLess(size, 1_000_000)  # Thirty articles are 3.6 MB.
        self.assertEqual(len(self.call(self.alice, "shelf")["items"]), 30)

    def test_the_files_beside_the_database_stay_while_the_service_runs(self):
        log = Path(f"{self.path}-wal")
        self.put(self.alice, "a", "正文")
        self.assertFalse(log.exists())
        with self.space.kept_open():
            self.put(self.alice, "b", "正文")
            self.assertTrue(log.exists())
        self.assertFalse(log.exists())

    def test_what_is_quick_does_not_wait_behind_lists(self):
        with patch.object(workspace, "TURN_WAIT", 0.05), self.space.reading(self.alice["token"]), self.space.reading(self.bob["token"]):
            for who in (self.alice, self.bob):
                self.assertEqual(self.call(who, "capabilities")["member"], who["id"])
            with self.assertRaises(sqlite3.OperationalError):
                self.call(self.alice, "shelf")

    def test_places_are_shared_among_callers(self):
        turns, order = Turns(2, 1), []
        self.assertTrue(turns.enter("a", 0) and turns.enter(None, 0))

        def wait(name):
            self.assertTrue(turns.enter(name, 5))
            order.append(name)
        threads = []
        for name in ("a", None, "b"):
            threads.append(threading.Thread(target=wait, args=(name,)))
            threads[-1].start()
            while sum(map(len, turns.waiting.values())) < len(threads):
                time.sleep(0.005)
        self.assertFalse(turns.enter("a", 0.01))
        turns.leave("a")
        threads[0].join(5)
        turns.leave("a")
        threads[2].join(5)
        # The scheduler waits under no name. It must be let in like everyone else.
        turns.leave(None)
        threads[1].join(5)
        self.assertEqual(order, ["a", "b", None])
        turns.leave("b")
        turns.leave(None)
        self.assertEqual((turns.free, len(turns.waiting), len(turns.inside)), (2, 0, 0))

    def test_one_member_leaves_places_for_the_others(self):
        self.call(self.alice, "capabilities")
        inside, done = [], threading.Event()

        def hold():
            with self.space.reading(self.alice["token"]):
                inside.append(1)
                done.wait(10)
        threads = [threading.Thread(target=hold) for _ in range(8)]
        for thread in threads:
            thread.start()
        time.sleep(0.2)
        with patch.object(workspace, "TURN_WAIT", 0.5):
            self.assertEqual(self.call(self.bob, "shelf")["items"], [])
        self.assertEqual(len(inside), 1)
        done.set()
        for thread in threads:
            thread.join()
        self.assertEqual((self.space.lists.free, len(inside)), (workspace.LISTS_AT_ONCE, 8))

    def test_lists_find_their_rows_in_indexes(self):
        # A list that looks at the documents of the whole service gets slower with every new member.
        with self.space.reading(OWNER) as c:
            args = dict(me="x", now=0, guest=False)
            library._prepare(c, args)
            c.create_function("doc_hash", 1, fingerprint)
            plan = [row[3] for row in c.execute("EXPLAIN QUERY PLAN " + library._ROWS, args)]
        self.assertTrue(any("docs_listed (id=?)" in step for step in plan), plan)
        self.assertTrue(any("jobs_listed (owner=? AND state=?)" in step for step in plan), plan)
        self.assertFalse([step for step in plan if step.startswith("SCAN") and "docs_shared" not in step and step != "SCAN x"], plan)

    def test_blank_texts_are_recognized_alike_everywhere(self):
        with self.space.reading(OWNER) as c:
            for text in (None, "", " ", reading._EDGE, reading._EDGE + "字", "\0", "\x1c", "a\0b", "\u200b", "'"):
                self.assertEqual(bool(c.execute(f"SELECT {reading.filled('t')} FROM (SELECT ? t)", (text,)).fetchone()[0]),
                                 reading.has_text(text), repr(text))

    def test_the_address_of_an_article_follows_its_text(self):
        first, second = "https://example.com/1", "https://example.com/2"
        self.put(self.alice, "a", f"链接: {first}\n\n正文")

        def found():
            with self.space.reading(OWNER) as c:
                return history.library(c, self.alice["id"])
        self.assertEqual(found(), {history.identity(first)[0]: "a"})
        self.put(self.alice, "a", f"链接: {second}\n\n正文", base=1)
        self.assertEqual(found(), {history.identity(second)[0]: "a"})
        # An older version of the service replaces the text and leaves the noted address alone.
        with self.space.transaction() as c:
            c.execute("UPDATE docs SET body=?,rev=3 WHERE id='a'", (f"链接: {first}\n\n正文",))
            c.execute("UPDATE doc_texts SET since=3 WHERE doc='a'")
        self.assertEqual(found(), {history.identity(first)[0]: "a"})
        Workspace(self.path, "cloud")
        with sqlite3.connect(self.path) as c:
            self.assertEqual(c.execute("SELECT since,item FROM doc_links").fetchall(), [(3, history.identity(first)[0])])

    def test_the_article_written_last_stands_for_its_address(self):
        url = "https://example.com/1"
        for key, body in (("z", "短"), ("a", "更长的正文"), ("m", "正文")):
            self.put(self.alice, key, f"链接: {url}\n\n{body}")
            with self.space.reading(OWNER) as c:
                self.assertEqual(history.library(c, self.alice["id"]), {history.identity(url)[0]: key})

    def test_the_stress_tool_runs(self):
        done = subprocess.run([sys.executable, PROJECT / "tools/stress-cloud.py", "--members", "3", "--docs", "4", "--jobs", "2",
                               "--sources", "1", "--active", "3", "--seconds", "1", "--pause", "0.1"],
                              capture_output=True, text=True, timeout=60)
        self.assertEqual(done.returncode, 0, done.stderr)
        self.assertIn("3 台设备同时使用", done.stdout)
        self.assertNotIn("{", done.stdout, "a request failed")


if __name__ == "__main__":
    unittest.main()
