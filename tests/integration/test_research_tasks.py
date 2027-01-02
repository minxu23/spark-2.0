"""What a member's shelf tells research, and research that runs on the server."""
import json
from pathlib import Path
import sqlite3
import threading
import time
import unittest
import uuid
from contextlib import closing
from unittest.mock import patch

from packages.episodes import models
from packages.foundation import materials, research_tasks, restoration, tracking_model
from packages.foundation.workspace import Workspace
from test_cloud_episodes import CHOICE, KEY, OWNER, Server, Worker

FORMATS = Path(__file__).parents[2] / "contracts/formats"
DOLLAR = 1_000_000


class Shelf(Server):
    def setUp(self):
        super().setUp()
        self.me = self.call(self.alice, "capabilities")["member"]
        self.life = self.call(self.alice, "capabilities")["workspace"]

    def put(self, token, key, body, base=0, title=None):
        return self.call(token, "put", id=key, base=base, title=title or "标题 " + key, body=body, request=uuid.uuid4().hex)["rev"]

    def changes(self, token, cursor=None, **more):
        page = self.call(token, "material_changes", **({"after": cursor} if cursor else {}), **more)
        return page, [f"{one['material']} {one['kind']}" for one in page["changes"]]


class Changes(Shelf):
    def test_shared_cases_of_the_format(self):
        for case in json.loads((FORMATS / "material.json").read_text())["directory"]:
            # Names of files and their text are matters of the Mac. Here an article keeps its name for life.
            if "换了位置" in case["name"]:
                continue
            with self.subTest(case["name"]), self.space.transaction() as c:
                who = case["name"]
                steps = [case[key] for key in ("before", "between", "now") if case.get(key) is not None]
                for found in steps:
                    library = {one["id"]: (one["revision"], one.get("health") != "withheld" and one.get("permission", "cloudModel") == "cloudModel") for one in found}
                    materials.update(c, who, 1, library)
                rows = c.execute("SELECT material||' '||kind FROM material_log WHERE member=? ORDER BY sequence", (who,)).fetchall()
                self.assertEqual(sorted(row[0] for row in rows), sorted(case["changes"]))

    def test_only_changes_of_the_text_count(self):
        rev = self.put(self.alice, "a", "一。")
        page, found = self.changes(self.alice)
        self.assertEqual((found, page["isReset"]), ([], False))
        rev = self.put(self.alice, "a", "一。", rev, title="新题目")
        bob = self.call(self.bob, "capabilities")["member"]
        rev = self.call(self.alice, "share", id="a", rev=rev, scope="member", member=bob, seconds=3600)["rev"]
        self.assertEqual(self.changes(self.alice, page["next"])[1], [])
        self.put(self.alice, "a", "二。", rev)
        self.put(self.alice, "b", "三。")
        page, found = self.changes(self.alice, page["next"], limit=1)
        self.assertEqual((found, page["hasMore"]), (["a revised"], True))
        page, found = self.changes(self.alice, page["next"])
        self.assertEqual((found, page["hasMore"]), (["b added"], False))
        text = self.call(self.alice, "material_text", material="b", revision=page["changes"][0]["revision"])
        self.assertEqual(text["paragraphs"], ["三。"])
        self.assertIsNone(self.call(self.alice, "material_text", material="b", revision="9")["paragraphs"])

    def test_nobody_learns_of_what_is_not_open_to_them(self):
        start = {token: self.changes(token)[0]["next"] for token in (self.alice, self.bob)}
        rev = self.put(self.alice, "secret", "私人的。")
        self.changes(self.alice, start[self.alice])
        page, found = self.changes(self.bob, start[self.bob])
        self.assertEqual((found, page["next"]), ([], start[self.bob]))   # not even by a gap in the numbers
        for revision in (str(rev), "1"):
            self.assertIsNone(self.call(self.bob, "material_text", material="secret", revision=revision)["paragraphs"])
        self.assertEqual(self.call(self.bob, "reading_progress", items={"secret": dict(fraction=.5, updated=1)}, after=0)["missing"], ["secret"])
        bob = self.call(self.bob, "capabilities")["member"]
        rev = self.call(self.alice, "share", id="secret", rev=rev, scope="member", member=bob, seconds=3600)["rev"]
        page, found = self.changes(self.bob, start[self.bob])
        self.assertEqual(found, ["secret added"])
        # It may be read, and not be given to a model of the reader's choice.
        self.assertIsNone(self.call(self.bob, "material_text", material="secret", revision=page["changes"][0]["revision"])["paragraphs"])
        self.call(self.alice, "archive", id="secret", rev=rev)
        self.assertEqual(self.changes(self.bob, page["next"])[1], ["secret removed"])

    def test_guests_and_strangers_are_refused(self):
        guest = self.space.call("join", self.space.call("invite", OWNER, {"role": "guest"})["invitation"], {})["token"]
        for op in (*materials.OPERATIONS, *research_tasks.OPERATIONS):
            self.refused("read_only", guest, op)
            self.refused("access_denied", "x" * 43, op)

    def test_a_cursor_of_another_life_or_too_old_starts_anew(self):
        page, _ = self.changes(self.alice)
        for cursor in (dict(epoch="other", sequence=0), dict(page["next"], sequence=7)):
            self.assertIs(self.changes(self.alice, cursor)[0]["isReset"], True)
        with patch.object(materials, "KEPT", 2):
            for key in "abcd":
                self.put(self.alice, key, key)
            self.assertIs(self.changes(self.alice, page["next"])[0]["isReset"], True)
        for bad in (dict(epoch="x"), dict(page["next"], sequence=True), []):
            self.refused("invalid_request", self.alice, "material_changes", after=bad)

    def test_progress_goes_to_the_other_devices_and_the_later_one_counts(self):
        self.put(self.alice, "a", "一。")
        phone = self.call(self.call(self.alice, "pair")["pairing"], "redeem", label="phone")["token"]
        now = int(time.time() * 1000)
        sent = self.call(self.alice, "reading_progress", items={"a": dict(fraction=.5, updated=now)}, after=0)
        self.assertEqual(sent["items"], {"a": dict(fraction=.5, updated=now)})
        late = self.call(phone, "reading_progress", items={"a": dict(fraction=.2, updated=now - 5)}, after=0)
        self.assertEqual(late["items"]["a"]["fraction"], .5)
        self.assertEqual(self.call(phone, "reading_progress", items={}, after=late["next"])["items"], {})
        self.call(phone, "reading_progress", items={"a": dict(fraction=.9, updated=now + 5)}, after=late["next"])
        self.assertEqual(self.call(self.alice, "reading_progress", items={}, after=sent["next"])["items"]["a"]["fraction"], .9)
        self.assertEqual(self.call(self.bob, "reading_progress", items={}, after=0)["items"], {})
        self.assertEqual(self.call(self.alice, "reading_progress", items={}, after=99)["next"], 2)
        for bad in (dict(fraction=2, updated=now), dict(fraction=.1, updated=now + 10**9), dict(fraction="1", updated=now)):
            self.refused("invalid_request", self.alice, "reading_progress", items={"a": bad}, after=0)


class Research(Shelf):
    def setUp(self):
        super().setUp()
        self.reply = dict(text="单价下降。[1]", sourceIndices=[0], usage=[1000, 1000])
        self.space.worker = Worker(answer=self.answered)
        self.space.research = dict(daily=20 * DOLLAR, price=(5, 25), stated=False)
        self.choose(self.alice)
        self.put(self.alice, "a", "第一段。\n\n第二段。")
        self.hook = None

    def answered(self, task, note):
        if self.hook:
            self.hook()
        if isinstance(self.reply, Exception):
            raise self.reply
        return self.reply

    def task(self, *names, token=None, **changes):
        token = token or self.alice
        found = self.library(token)
        task = dict(id=str(uuid.uuid4()).upper(), kind="topic", question="单价怎么变？", place="cloud",
                    scope=dict(space=self.life, member=self.call(token, "capabilities")["member"],
                               materials=[dict(material=name, revision=found.get(name, ("1",))[0]) for name in names or ("a",)]),
                    consent=dict(usesCloudModel=True, limit=10 * DOLLAR, until=int(time.time()) + 86400))
        return {**task, **changes}

    def library(self, token):
        who = self.call(token, "capabilities")["member"]
        with self.space.transaction() as c:
            return materials.library(c, who, int(time.time()))

    def run_all(self, **more):
        for _ in range(30):
            if not research_tasks.tick(self.space, **more):
                return
        self.fail("does not end")

    def state(self, task, token=None):
        return self.call(token or self.alice, "research_progress", id=task["id"])

    def spent(self):
        with self.space.transaction() as c:
            return c.execute("SELECT coalesce(sum(spent),0) FROM research_costs").fetchone()[0]

    def test_a_report_with_its_sources_and_what_it_cost(self):
        task = self.task()
        started = self.call(self.alice, "research_start", task=task)
        self.assertEqual((started["state"], started["task"], started["spent"]), ("waiting", task["id"], 0))
        self.assertEqual(self.call(self.alice, "research_start", task=task), started)   # after a lost answer
        self.refused("request_changed", self.alice, "research_start", task=dict(task, question="另一个"))
        self.run_all()
        done = self.state(task)
        self.assertEqual((done["state"], done["done"], done["all"], done["spent"]), ("finished", 2, 2, 60_000))
        self.assertEqual(self.spent(), 60_000)
        report = self.call(self.alice, "report_get", id=done["result"])
        self.assertEqual([(one["state"], one["quote"]) for one in report["sources"]], [("current", "第一段。")])
        body = self.call(self.alice, "reader", kind="doc", id=done["result"])["body"]
        self.assertIn("模型 some/model", body)
        first, second = self.space.worker.seen
        self.assertEqual(([len(one["materials"]) for one in (first, second)], first["kind"], second["kind"]), ([2, 1], "research", "report"))
        self.assertNotIn(KEY, json.dumps(self.call(self.alice, "research_list")))
        self.refused("not_found", self.bob, "report_get", id=done["result"])

    def test_shared_cases_of_the_format(self):
        for case in json.loads((FORMATS / "research-task.json").read_text())["cases"]:
            if case.get("place") == "mac" or case.get("permission") == "localOnly":
                continue   # never on a server
            with self.subTest(case["name"]), self.space.transaction() as c:
                task = json.loads((FORMATS / "research-task.json").read_text())["task"]
                task["scope"]["space"] = self.life if case.get("space") is None else case["space"]
                if not case.get("consent", True):
                    del task["consent"]
                usable = case.get("health") != "withheld" and "permission" not in case
                found = {} if case.get("missing") else {"a": (case.get("revision", "r1"), usable)}
                self.assertEqual(research_tasks.refusal(c, "cloud", case.get("member", "m"), task, case.get("now", 1500), found), case["refusal"])

    def test_a_paired_phone_starts_one_within_the_same_limits(self):
        phone = self.call(self.call(self.alice, "pair")["pairing"], "redeem", label="phone")["token"]
        found = self.call(phone, "capabilities")["research"]
        self.assertEqual(found, self.call(self.alice, "capabilities")["research"])
        self.assertTrue(found["topic"] and found["tracking"])
        self.assertEqual(found["model"], dict(provider=CHOICE["provider"], name=CHOICE["model"]))
        self.assertNotIn(KEY, json.dumps(self.call(phone, "capabilities")))
        task = self.task()
        self.assertEqual(self.call(phone, "research_start", task=task)["state"], "waiting")
        # The task is the member's, so the same once more from the Mac is no second one.
        self.call(self.alice, "research_start", task=task)
        self.assertEqual([one["task"] for one in self.call(self.alice, "research_list")["items"]], [task["id"].upper()])
        self.refused("research_consent", phone, "research_start", task={key: part for key, part in self.task().items() if key != "consent"})
        # The phone still cannot look at the key's settings or change them.
        for op in ("model_settings", "model_remove"):
            self.refused("primary_only", phone, op)

    def test_what_the_member_is_told_before_agreeing(self):
        contract = json.loads((FORMATS / "research-task.json").read_text())
        self.put(self.bob, "foreign", "别人的。")
        self.put(self.alice, "long", "一二三四。" * 2000 + "\n\n" + "五六七八。" * 2000)
        said = self.call(self.alice, "research_prepare", materials=["a", "long", "foreign"], question="单价怎么变？")
        self.assertEqual([set(one) for one in said["materials"]], [set(contract["prepared"]["materials"][0])] * 3)
        self.assertEqual(set(said), set(contract["prepared"]))
        self.assertEqual([(one["revision"] != "", one["usable"]) for one in said["materials"]], [(True, True), (True, True), (False, False)])
        # With exactly this limit the whole task runs, and it never costs more.
        task = self.task("a", "long", consent=dict(usesCloudModel=True, limit=said["most"], until=int(time.time()) + 86400))
        self.assertEqual([one["revision"] for one in task["scope"]["materials"]], [one["revision"] for one in said["materials"][:2]])
        del self.reply["usage"]
        self.call(self.alice, "research_start", task=task)
        self.run_all()
        state = self.state(task)
        self.assertEqual((state["state"], state["all"]), ("finished", said["parts"]))
        self.assertLessEqual(state["spent"], said["most"])
        listed = self.call(self.alice, "research_list")["items"][0]
        self.assertEqual((listed["question"], listed["materials"], listed["limit"]), ("单价怎么变？", 2, said["most"]))
        self.assertLessEqual(set(contract["listed"]), set(listed))
        self.assertEqual(self.call(self.alice, "research_prepare", materials=["a"], question="问")["left"], 20 * DOLLAR - state["spent"])
        self.assertEqual(self.call(self.alice, "research_prepare", materials=["foreign"], question="问")["most"], 0)
        for bad in (dict(materials=[], question="问"), dict(materials=["a", "a"], question="问"), dict(materials=["a"], question=""), dict(materials=[1], question="问")):
            self.refused("invalid_request", self.alice, "research_prepare", **bad)
        self.refused("model_unavailable", self.bob, "research_prepare", materials=["foreign"], question="问")
        self.space.research["daily"] = DOLLAR // 100
        self.refused("daily_limit", self.alice, "research_prepare", materials=["a"], question="问")

    def test_a_start_names_the_model_and_a_known_task_is_always_found(self):
        said = self.call(self.alice, "research_prepare", materials=["a"], question="问")
        task = self.task()
        self.refused("research_model", self.alice, "research_start", task=task, model=dict(said["model"], name="other/model"))
        self.refused("invalid_request", self.alice, "research_start", task=task, model="m")
        first = self.call(self.alice, "research_start", task=task, model=said["model"])
        self.space.research = None
        self.assertEqual(self.call(self.alice, "research_start", task=task, model=said["model"]), first)
        self.refused("research_disabled", self.alice, "research_start", task=self.task())

    def test_paragraphs_that_are_all_too_long_are_counted(self):
        self.put(self.alice, "wall", "字" * 13_000)
        said = self.call(self.alice, "research_prepare", materials=["wall"], question="问")
        self.assertEqual((said["materials"][0]["usable"], said["most"], said["skipped"]), (True, 0, 1))

    def test_the_entrance_says_why_it_is_closed(self):
        contract = json.loads((FORMATS / "research-task.json").read_text())["entry"]

        def reason(token=None):
            said = self.call(token or self.alice, "capabilities")["research"]
            self.assertEqual((said["version"], said["topic"]), (2, said["reason"] == ""))
            self.assertIn(said["reason"], [*contract["reasons"], ""])
            return said["reason"]
        guest = self.space.call("join", self.space.call("invite", OWNER, {"role": "guest"})["invitation"], {})["token"]
        self.assertEqual((reason(), reason(self.bob), reason(guest)), ("", "model", "role"))
        with patch.object(research_tasks, "price_of", lambda *_: None):
            self.assertEqual(reason(), "price")
        self.space.research = None
        self.assertEqual(reason(), "off")

    def test_nothing_starts_without_the_switch_or_the_rights(self):
        self.refused("model_unavailable", self.bob, "research_start", task=self.task(token=self.bob, **{"scope": dict(
            space=self.life, member=self.call(self.bob, "capabilities")["member"], materials=self.own(self.bob))}))
        self.space.research = None
        self.refused("research_disabled", self.alice, "research_start", task=self.task())
        self.assertIs(self.call(self.alice, "capabilities")["research"]["topic"], False)
        self.assertIs(research_tasks.tick(self.space), False)
        self.assertEqual(self.space.worker.seen, [])

    def own(self, token):
        self.put(token, "own", "自己的。")
        return [dict(material="own", revision=self.library(token)["own"][0])]

    def test_only_own_material_is_ever_sent(self):
        rev = self.put(self.bob, "b", "别人的一段。")
        self.call(self.bob, "share", id="b", rev=rev, scope="member", member=self.me, seconds=3600)
        self.assertIs(self.library(self.alice)["b"][1], False)
        self.refused("research_material", self.alice, "research_start", task=self.task("b"))
        shared = dict(kind="doc", id="b", rev=rev + 1, section="body", paragraph=0, quote="别人的一段。")
        self.call(self.alice, "report_save", id="r", base=0, title="报告", body="引用。[1]", request="r", sources=[shared])
        self.refused("research_material", self.alice, "research_start", task=self.task("r"))
        self.refused("research_material", self.alice, "research_start", task=self.task("nobody"))
        hidden = self.task(kind="tracking")
        hidden["scope"]["materials"] = [dict(material="nobody", revision="1")]
        self.refused("research_material", self.alice, "research_start", task=hidden)
        bob = self.call(self.bob, "capabilities")["member"]
        for scope in (dict(member=bob), dict(space="other")):
            task = self.task()
            task["scope"].update(scope)
            self.refused("research_stranger", self.alice, "research_start", task=task)
        self.refused("research_stranger", self.alice, "research_start", task=self.task(place="mac"))
        self.assertEqual(self.space.worker.seen, [])

    def test_nobody_else_sees_or_stops_a_task(self):
        task = self.task()
        self.call(self.alice, "research_start", task=task)
        for op, more in (("research_progress", {}), ("research_stop", {}), ("research_findings", dict(after=0))):
            self.refused("not_found", self.bob, op, id=task["id"], **more)
            self.refused("not_found", OWNER, op, id=task["id"], **more)
        self.assertEqual(self.call(self.bob, "research_list")["items"], [])
        # The same id of another member is another task, and says nothing about the first.
        self.choose(self.bob)
        mine = self.task(token=self.bob, id=task["id"], scope=dict(space=self.life, member=self.call(self.bob, "capabilities")["member"],
                                                                   materials=self.own(self.bob)))
        self.call(self.bob, "research_start", task=mine)
        self.run_all()
        results = self.state(task)["result"], self.state(mine, self.bob)["result"]
        self.assertNotEqual(*results)
        self.assertEqual([one["text"] for one in self.space.worker.seen[0]["materials"] + self.space.worker.seen[1]["materials"]].count("自己的。"), 1)

    def test_it_ends_when_something_is_taken_away_before_or_during_a_step(self):
        gone = dict(
            material=lambda: self.put(self.alice, "a", "改过的。", self.call(self.alice, "reader", kind="doc", id="a")["rev"]),
            consent=lambda: self.choose(self.alice, model="other/model"),
            stranger=lambda: self.space.call("revoke", OWNER, {"id": self.me}))
        for reason, act in gone.items():
            for during in (False, True):
                with self.subTest(reason, during=during):
                    self.setUp()
                    task = self.task()
                    self.call(self.alice, "research_start", task=task)
                    self.hook = act if during else None
                    if not during:
                        act()
                    self.run_all()
                    with self.space.transaction() as c:
                        row = c.execute("SELECT state,refusal,result FROM research_tasks").fetchone()
                        self.assertEqual(tuple(row), ("refused", reason, None))
                        self.assertEqual(c.execute("SELECT count(*) FROM reports").fetchone()[0], 0)
                    self.assertEqual(len(self.space.worker.seen), int(during))

    def test_a_stop_counts_during_a_step(self):
        task = self.task()
        self.call(self.alice, "research_start", task=task)
        self.hook = lambda: self.call(self.alice, "research_stop", id=task["id"])
        self.run_all()
        found = self.state(task)
        self.assertEqual((found["state"], "result" in found, len(self.space.worker.seen)), ("finished", False, 1))
        self.assertGreater(found["spent"], 0)

    def test_sharing_in_between_does_not_matter(self):
        task = self.task()
        self.call(self.alice, "research_start", task=task)
        bob = self.call(self.bob, "capabilities")["member"]
        self.hook = lambda: self.call(self.alice, "share", id="a", rev=self.call(self.alice, "reader", kind="doc", id="a")["rev"],
                                      scope="member", member=bob, seconds=3600)
        self.run_all()
        self.assertEqual(self.state(task)["state"], "finished")
        self.refused("not_found", self.bob, "report_get", id=self.state(task)["result"])

    def test_it_never_goes_over_what_was_agreed(self):
        task = self.task()
        task["consent"]["limit"] = 1000
        self.call(self.alice, "research_start", task=task)
        self.run_all()
        self.assertEqual((self.state(task)["refusal"], self.space.worker.seen), ("consent", []))
        # A provider that does not count leaves the estimate standing, and the report does not fit any more.
        del self.reply["usage"]
        task = self.task()
        task["consent"]["limit"] = 3 * DOLLAR // 2
        self.call(self.alice, "research_start", task=task)
        self.run_all()
        found = self.state(task)
        self.assertEqual((found["state"], found["refusal"], len(self.space.worker.seen)), ("refused", "consent", 1))
        self.assertLessEqual(found["spent"], 3 * DOLLAR // 2)

    def test_the_day_has_a_limit_for_each_member(self):
        del self.reply["usage"]
        one = research_tasks.worst((5, 25), 100, 2, "research")
        self.space.research = dict(daily=one + 10_000, price=(5, 25), stated=False)
        task = self.task()
        self.call(self.alice, "research_start", task=task)
        self.run_all()
        self.assertEqual((self.state(task)["state"], len(self.space.worker.seen)), ("failed", 1))   # a report is over the limit of any day
        self.space.research = dict(daily=research_tasks.worst((5, 25), 200, 2, "report"), price=(5, 25), stated=False)
        task = self.task()
        self.call(self.alice, "research_start", task=task)
        self.run_all()
        self.assertEqual((self.state(task)["state"], len(self.space.worker.seen)), ("waiting", 1))   # the day is used up
        later = time.time() + 86_300
        self.run_all(clock=lambda: later + 200)
        self.assertEqual(self.state(task)["state"], "refused")   # the consent ended in the meantime

    def test_the_worst_case_covers_both_requests(self):
        from packages.episodes import answers
        said = "字" * 200
        task = dict(kind="research", question=said, history=[], materials=[dict(title=said, text=said)] * 60)
        size = 60 * 2 * len(said.encode()) + len(said.encode())
        sent = []
        with self.assertRaises(Exception):
            answers.write(task, lambda asked, room: sent.append((len(asked.encode()), room)) or "没有出处")
        room = research_tasks.ROOM["research"]
        self.assertEqual([one[1] for one in sent], [room, room])
        self.assertGreater(research_tasks.worst((5, 25), size, 60, "research"), sum(one[0] * 5 + one[1] * 25 for one in sent))
        self.assertLess(research_tasks.worst(research_tasks.PRICE, research_tasks.REPORT * 3, 50, "report"), research_tasks.DAILY)

    def test_after_a_restart_the_step_is_done_again_and_its_cost_stays(self):
        task = self.task()
        self.call(self.alice, "research_start", task=task)
        stop = threading.Event()
        self.hook = stop.set
        self.assertIs(research_tasks.tick(self.space, stop=stop), False)
        before = self.state(task)
        self.assertEqual(before["state"], "running")
        self.assertGreater(before["spent"], 0)
        self.hook = None
        research_tasks.recover(self.space)
        self.run_all()
        after = self.state(task)
        self.assertEqual((after["state"], after["spent"]), ("finished", before["spent"] + 60_000))

    def test_faults_end_a_task_without_words_in_the_log(self):
        for reply in (RuntimeError("secret"), dict(error="model_key"), dict(text="x"), dict(text="x", sourceIndices=[9])):
            with self.subTest(str(reply)), patch("builtins.print") as said:
                self.reply = reply
                task = self.task()
                self.call(self.alice, "research_start", task=task)
                self.run_all()
                self.assertEqual(self.state(task)["state"], "failed")
                self.assertNotIn("secret", str(said.call_args_list))

    def test_materials_that_say_nothing_end_without_a_report(self):
        self.reply = dict(text="资料没有提到。", sourceIndices=[])
        task = self.task()
        self.call(self.alice, "research_start", task=task)
        self.run_all()
        found = self.state(task)
        self.assertEqual((found["state"], "result" in found, len(self.space.worker.seen)), ("finished", False, 1))

    def test_long_materials_take_more_steps(self):
        self.put(self.alice, "long", "\n\n".join(f"{number}" + "字" * 5000 for number in range(6)))
        task = self.task("a", "long")
        self.call(self.alice, "research_start", task=task)
        self.run_all()
        self.assertEqual(self.state(task)["state"], "finished")
        for one in self.space.worker.seen[:-1]:
            self.assertLessEqual(sum(len(item["text"]) for item in one["materials"]), research_tasks.STEP)
        self.assertGreater(len(self.space.worker.seen), 3)

    def test_paragraphs_that_are_too_long_are_told(self):
        self.put(self.alice, "a", "短。\n\n" + "长" * 12_001, self.call(self.alice, "reader", kind="doc", id="a")["rev"])
        task = self.task()
        self.call(self.alice, "research_start", task=task)
        self.run_all()
        self.assertIn("有1段原文过长", self.call(self.alice, "reader", kind="doc", id=self.state(task)["result"])["body"])
        self.put(self.alice, "huge", "长" * 400_001)
        task = self.task("huge")
        self.call(self.alice, "research_start", task=task)
        self.run_all()
        self.assertEqual(self.state(task)["state"], "failed")

    def test_tracking_finds_changes_and_asks_no_model(self):
        self.put(self.bob, "foreign", "云帆 也在这里。")
        task = self.task(kind="tracking", question="云帆、星图")
        del task["consent"]["usesCloudModel"]
        self.refused("invalid_request", self.alice, "research_start", task=task)
        task["consent"]["usesCloudModel"] = False
        task["consent"]["until"] += 86_400 * 3
        self.call(self.alice, "research_start", task=task)
        self.assertIs(research_tasks.tick(self.space), False)   # a day later
        self.put(self.alice, "a", "改过。", self.call(self.alice, "reader", kind="doc", id="a")["rev"])
        self.put(self.alice, "n", "今天 星图 发布。")
        self.put(self.alice, "m", "无关。")
        later = time.time() + 86_500
        self.run_all(clock=lambda: later)
        found = self.call(self.alice, "research_findings", id=task["id"], after=0)
        self.assertEqual([(one["material"], one["reason"], one["word"]) for one in found["items"]], [("a", "revised", ""), ("n", "added", "星图")])
        self.assertTrue(all(one["title"] for one in found["items"]))
        sample = json.loads((FORMATS / "research-task.json").read_text())["found"]
        self.assertEqual((set(found), set(found["items"][0])), (set(sample), set(sample["items"][0])))
        self.assertEqual((self.state(task)["state"], self.state(task)["spent"], self.space.worker.seen), ("waiting", 0, []))
        self.run_all(clock=lambda: later + 86_400 * 4)
        self.assertEqual(self.state(task)["refusal"], "consent")

    def tracked(self, answer, **settings):
        """A tracking task with four new materials, and a stand-in for the small model."""
        self.space.tracker = dict(model="small")
        self.asked = []

        def related(tracker, subject, title, text, word=""):
            self.asked.append((text, word))
            said = answer(text)
            if said is None:
                raise tracking_model.Problem(502, "tracking_model")
            return said
        patcher = patch.object(tracking_model, "related", related)
        patcher.start()
        self.addCleanup(patcher.stop)
        task = self.task(kind="tracking", question="云帆、星图", **settings)
        task["consent"].update(usesCloudModel=False, until=task["consent"]["until"] + 86_400 * 30)
        self.call(self.alice, "research_start", task=task)
        for key, body in dict(n="今天 星图 发布。", m="无关。", o="StarMap 的新进展。", p="顺带提到 云帆。").items():
            self.put(self.alice, key, body)
        self.later = time.time() + 86_500
        self.run_all(clock=lambda: self.later)
        return task

    def looks(self, **more):
        with patch("builtins.print"):
            while research_tasks.look(self.space, **(dict(clock=lambda: self.later) | more)):
                pass

    def found(self, task):
        page = self.call(self.alice, "research_findings", id=task["id"], after=0)
        return {one["material"]: (one["word"], one["related"]) for one in page["items"]}, page["waiting"], page["missed"]

    def test_the_small_model_adds_what_names_miss_and_takes_nothing_away(self):
        task = self.tracked(lambda text: "发布" in text or "StarMap" in text)
        self.assertEqual(self.found(task), ({}, 4, 0))
        self.looks()
        self.assertEqual(self.found(task), (dict(n=("星图", True), o=("", True), p=("云帆", False)), 0, 0))
        self.assertEqual((self.state(task)["spent"], self.space.worker.seen), (0, []))
        self.assertEqual(self.call(self.alice, "capabilities")["research"]["trackingModel"], "small")
        self.space.tracker = None
        self.assertEqual(self.call(self.alice, "capabilities")["research"]["trackingModel"], "")
        self.assertIs(research_tasks.look(self.space), False)

    def test_without_an_answer_names_still_count_and_the_rest_is_told(self):
        task = self.tracked(lambda text: None)
        self.looks()
        self.assertEqual(self.found(task), (dict(n=("星图", None), p=("云帆", None)), 2, 0))
        for _ in range(2):
            self.later += 3601
            self.looks()
        self.assertEqual(self.found(task)[1:], (0, 2))

    def test_the_small_model_reads_only_what_the_member_still_has_and_wants(self):
        hooks = []

        def answer(text):
            if hooks:
                hooks.pop()()
            return True
        task = self.tracked(answer)
        self.put(self.alice, "n", "换过的。", self.call(self.alice, "reader", kind="doc", id="n")["rev"])   # before it was read
        hooks.append(lambda: self.call(self.alice, "archive", id="m", rev=self.call(self.alice, "reader", kind="doc", id="m")["rev"]))   # while it is read
        self.looks()
        self.assertEqual((set(self.found(task)[0]), self.found(task)[1:]), ({"n", "o", "p"}, (0, 0)))
        read = [text for text, _ in self.asked]
        self.assertIn("换过的。", read)
        self.assertNotIn("今天 星图 发布。", read)

    def test_a_stopped_tracking_reads_nothing_more(self):
        task = self.tracked(lambda text: True)
        self.call(self.alice, "research_stop", id=task["id"])
        self.looks()
        self.assertEqual((self.found(task), self.asked), (({}, 0, 0), []))

    def test_names_are_not_lost_when_the_model_is_taken_away(self):
        task = self.tracked(lambda text: True)
        self.space.tracker = None
        self.run_all(clock=lambda: self.later + 86_500)
        self.assertEqual(self.found(task), (dict(n=("星图", None), p=("云帆", None)), 0, 2))

    def test_more_than_a_day_can_hold_is_told(self):
        with patch.object(research_tasks, "LOOKS", 1):
            task = self.tracked(lambda text: True)
            self.looks()
        found, waiting, missed = self.found(task)
        self.assertTrue({"n", "p"} <= set(found))
        self.assertEqual((waiting, len(found) + missed), (0, 4))

    def test_a_restored_backup_starts_nothing(self):
        task = self.task()
        self.call(self.alice, "research_start", task=task)
        cursor = self.changes(self.alice)[0]["next"]
        old = self.root / "old.sqlite"
        with closing(sqlite3.connect(self.space.path)) as now, closing(sqlite3.connect(old)) as copy:
            now.backup(copy)
        restored = Workspace(old, "cloud", enabled=True)
        self.assertTrue(restoration.settle(restored, self.space.path)["same"])
        with restored.transaction() as c:
            self.assertEqual(tuple(c.execute("SELECT state,refusal FROM research_tasks").fetchone()), ("refused", "consent"))
        self.assertIs(restored.call("material_changes", self.alice, dict(after=cursor))["isReset"], True)

    def test_only_so_many_tasks_are_open_and_kept(self):
        with patch.object(research_tasks, "OPEN", 2), patch.object(research_tasks, "KEPT", 1):
            tasks = [self.task() for _ in range(3)]
            for task in tasks[:2]:
                self.call(self.alice, "research_start", task=task)
            self.refused("research_full", self.alice, "research_start", task=tasks[2])
            self.run_all()
            self.call(self.alice, "research_start", task=tasks[2])
            self.assertEqual(len(self.call(self.alice, "research_list")["items"]), 2)

    def test_what_the_administrator_sets(self):
        self.assertIsNone(research_tasks.settings({}))
        self.assertEqual(research_tasks.settings(dict(SPARK_RESEARCH="1")), dict(daily=research_tasks.DAILY, price=research_tasks.PRICE, stated=False))
        self.assertEqual(research_tasks.settings(dict(SPARK_RESEARCH="1", SPARK_RESEARCH_DAILY_USD="0.5", SPARK_RESEARCH_PRICE_USD="1,2")),
                         dict(daily=500_000, price=(1.0, 2.0), stated=True))
        for wrong in (dict(SPARK_RESEARCH_DAILY_USD="x"), dict(SPARK_RESEARCH_DAILY_USD="nan"), dict(SPARK_RESEARCH_DAILY_USD="-1"), dict(SPARK_RESEARCH_PRICE_USD="1")):
            with self.subTest(wrong), patch("builtins.print"):
                self.assertIsNone(research_tasks.settings(dict(wrong, SPARK_RESEARCH="1")))

    def test_the_service_takes_it_up_and_an_upgrade_keeps_it(self):
        from deploy.cloud import manage
        from servers.service import service
        with patch.dict("os.environ", SPARK_RESEARCH="1", SPARK_RESEARCH_DAILY_USD="2"):
            with service(self.root / "cloud", "cloud", initialize=True) as session:
                self.assertEqual(session.workspace.research["daily"], 2 * DOLLAR)
                self.assertIs(session("capabilities")["research"]["tracking"], True)
                self.assertTrue(any(thread.name == "research" for thread in threading.enumerate()))
            self.assertFalse(any(thread.name == "research" for thread in threading.enumerate()))
        with service(self.root / "cloud", "cloud") as session:
            self.assertIsNone(session.workspace.research)
        file = self.root / "env"
        file.write_text("SPARK_PORT=18762\nSPARK_RESEARCH=1\nSPARK_RESEARCH_PRICE_USD=3,15\nOTHER=x\n")
        small = dict(SPARK_TRACKING_URL="http://127.0.0.1:8080/v1", SPARK_TRACKING_MODEL="small-4b")
        with patch.object(manage, "SETTINGS", file):
            self.assertEqual(manage.settings(), dict(SPARK_PORT="18762", SPARK_QUOTA="100", SPARK_RESEARCH="1", SPARK_RESEARCH_PRICE_USD="3,15"))
            file.write_text("".join(f"{key}={part}\n" for key, part in small.items()))
            self.assertEqual(manage.settings(), dict(SPARK_PORT="18762", SPARK_QUOTA="100", **small))
            file.write_text("SPARK_TRACKING_URL=https://example.com/v1\n")
            with self.assertRaises(manage.Failure):
                manage.settings()

    def test_the_bill_of_the_provider_counts(self):
        self.reply["cost"] = 1234
        task = self.task()
        self.call(self.alice, "research_start", task=task)
        self.run_all()
        self.assertEqual((self.state(task)["spent"], self.spent()), (2468, 2468))

    def test_a_model_without_a_known_price_gets_nothing(self):
        for choice, price in ((dict(provider="anthropic", model="claude-opus-5-6"), [4, 20]), (dict(provider="anthropic", model="claude-haiku-4-5-20251001"), [1, 5]),
                              (dict(provider="anthropic", model="claude-unknown-9"), []), (dict(provider="compatible", base="https://example.com/v1"), [])):
            with self.subTest(choice["model"] if "model" in choice else "compatible"):
                self.choose(self.alice, **choice)
                self.assertEqual(self.call(self.alice, "capabilities")["research"]["price"], price)
                if not price:
                    self.refused("price_unknown", self.alice, "research_start", task=self.task())
        self.space.research["stated"] = True
        self.assertEqual(self.call(self.alice, "capabilities")["research"]["price"], [5, 25])

    def test_openrouter_is_told_the_highest_price(self):
        task = self.task()
        self.call(self.alice, "research_start", task=task)
        self.run_all()
        self.assertEqual(self.space.worker.seen[0]["most"], [5, 25])
        sent = []
        reply = json.dumps(dict(choices=[dict(message=dict(content="好"))])).encode()
        for provider in ("openrouter", "anthropic"):
            try:
                models.complete(dict(CHOICE, provider=provider), "x", 10, post=lambda url, headers, body: sent.append(json.loads(body)) or (200, {}, reply), most=[5, 25])
            except Exception:
                pass   # the other provider answers in another form
        self.assertEqual([one.get("provider") for one in sent], [dict(max_price=dict(prompt=5, completion=25, request=0)), None])

    def test_the_count_of_the_provider_is_passed_on(self):
        for provider, content, count in (
                ("anthropic", dict(content=[dict(type="text", text="好")], usage=dict(input_tokens=3, output_tokens=4, cache_read_input_tokens=2)), (5, 4, None)),
                ("openrouter", dict(choices=[dict(message=dict(content="好"))], usage=dict(prompt_tokens=3, completion_tokens=4, cost=.0125)), (3, 4, 12_500)),
                ("openrouter", dict(choices=[dict(message=dict(content="好"))], usage=dict(prompt_tokens=3, completion_tokens=4, cost=.001, is_byok=True,
                                                                                          cost_details=dict(upstream_inference_cost=.01))), (3, 4, 11_000)),
                ("openrouter", dict(choices=[dict(message=dict(content="好"))]), None)):
            told = []
            models.complete(dict(CHOICE, provider=provider), "x", 10, post=lambda *_: (200, {}, json.dumps(content).encode()), used=told.append)
            self.assertEqual(told, [count])


del Server
if __name__ == "__main__":
    unittest.main()


class SmallModel(unittest.TestCase):
    def serve(self, reply, status=200):
        from http.server import BaseHTTPRequestHandler, HTTPServer
        seen = []

        class Handler(BaseHTTPRequestHandler):
            def do_POST(self):
                seen.append((self.path, json.loads(self.rfile.read(int(self.headers["Content-Length"])))))
                self.send_response(status)
                self.send_header("Location", "http://127.0.0.1:1/")
                self.end_headers()
                self.wfile.write(reply if type(reply) is bytes else json.dumps(dict(choices=[dict(message=dict(content=reply))])).encode())

            def log_message(self, *_):
                pass
        server = HTTPServer(("127.0.0.1", 0), Handler)
        thread = threading.Thread(target=server.serve_forever)
        thread.start()
        self.addCleanup(lambda: (server.shutdown(), thread.join(), server.server_close()))
        return tracking_model.settings(dict(SPARK_TRACKING_URL=f"http://localhost:{server.server_port}/v1/", SPARK_TRACKING_MODEL="small")), seen

    def test_a_clear_answer_and_nothing_else_counts(self):
        for said, meant in (("是", True), ("否。", False), ("<think>可能是</think>\n否", False)):
            with self.subTest(said):
                tracker, seen = self.serve(said)
                self.assertIs(tracking_model.related(tracker, "主题", "题目", "正文"), meant)
                self.assertEqual((seen[0][0], seen[0][1]["model"]), ("/v1/chat/completions", "small"))
        for said, status in (("是否不清楚", 200), (None, 200), (b"{", 200), (b"[]", 200), ("是", 500), ("是", 302), (b"x" * 200_000, 200)):
            with self.subTest(said=str(said)[:10], status=status):
                tracker, _ = self.serve(said, status)
                with self.assertRaises(tracking_model.Problem):
                    tracking_model.related(tracker, "主题", "题目", "正文")

    def test_only_an_address_of_the_administrator(self):
        def chosen(address, model="m"):
            return tracking_model.settings(dict(SPARK_TRACKING_URL=address, SPARK_TRACKING_MODEL=model))
        self.assertIsNone(tracking_model.settings({}))
        for address in ("http://127.0.0.1:8080/v1", "http://10.1.2.3/v1", "http://[::1]:8080/v1", "http://192.168.1.2:1"):
            self.assertTrue(chosen(address), address)
        with patch("builtins.print"):
            for address in ("http://8.8.8.8/v1", "https://127.0.0.1/v1", "http://example.com/v1", "http://169.254.169.254/v1", "http://0.0.0.0/v1", "http://a@127.0.0.1/v1", "http://127.0.0.1:x/", ""):
                self.assertIsNone(chosen(address), address)
            self.assertIsNone(chosen("http://127.0.0.1/v1", ""))

    def test_the_part_that_is_read(self):
        text = "头" * 3000 + "云帆" + "尾" * 3000
        self.assertIn("云帆", tracking_model.excerpt(text, "云帆"))
        self.assertLess(len(tracking_model.excerpt(text, "云帆")), 2200)
        self.assertEqual(len(tracking_model.excerpt(text, "")), 1500)

