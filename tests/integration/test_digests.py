"""大会总结, 节目总结 and 专题汇总 by the member's own model. Every text and answer here is made up."""
import json
import unittest
from unittest import mock

from packages.episodes import digest as writer
from packages.episodes.captions import Failure
from packages.foundation import digests
from test_cloud_episodes import Server, Worker

SHOW = "示例节目"


def note(quote, points, extra=""):
    return f"> {quote}\n\n## 本期要点\n\n- {points}{extra}\n\n## 整理稿\n\n不该发送的整理稿正文。\n"


OVERVIEW = """### 内容总结
讲示例内容，【1】最新。

### 长期主线
#### 甲线
说甲。

### 主题索引
主题：甲线
- 【1】
- 【2】
- 【99】
"""


def answers(task):
    replies = dict(show=OVERVIEW, topic="标题：示例专题\n\n### 主题综述\n综述。",
                   overview=json.dumps(dict(overview=["概览。"], trends=[dict(title="趋势", text="说明。", topics=[1])]), ensure_ascii=False),
                   views=json.dumps(dict(talks=[dict(id=1, why="值得。")], themes=[dict(name="分组", text="看点。", topics=[2, 9])]), ensure_ascii=False))
    return dict(answers=[replies[check] for check in task["checks"]])


class Digests(Server):
    def setUp(self):
        super().setUp()
        self.choose(self.alice)
        self.count = 0

    def put(self, title, body, token=None, category="播客", source=SHOW, key=None, base=0):
        self.count += 1
        key = key or f"d{self.count}"
        self.call(token or self.alice, "put", id=key, title=title, body=body, base=base, request=f"{key}-{self.count}",
                  category=category, source=source)
        return key

    def episodes(self):
        self.put("第一期", "发布: 2026-01-01\n\n" + note("第一期一句话", "第一期的要点"))
        self.put("第二期", "发布: 2026-02-01\n\n" + note("第二期一句话", "==划线的话==[^note-1]%%自己的注释%%",
                                                  "\n\n## 批注\n\n[^note-1]: 私下的批注"))
        self.put("没有小结", "只有正文。")

    def plan(self, token=None, **data):
        return self.call(token or self.alice, "digest_plan", **{**dict(category="播客", source=SHOW, kind="show"), **data})

    def start(self, **data):
        request = {**dict(category="播客", source=SHOW, kind="show"), **data}
        return self.call(self.alice, "digest_start", plan=self.plan(**request)["plan"], **request)

    def step(self, answer=answers):
        worker = Worker(digest=lambda task, note: answer(task))
        self.assertTrue(digests.step(self.space, worker))
        return worker.seen[0] if worker.seen else None

    def view(self, token=None, category="播客", source=SHOW):
        return self.call(token or self.alice, "digests", category=category, source=source)

    def body(self, key):
        return self.call(self.alice, "read", id=key)["body"]

    def test_only_summaries_of_ones_own_episodes_are_sent_without_annotations(self):
        self.episodes()
        self.put("别人的一期", note("别人的话", "别人的要点"), token=self.bob)
        offer = self.plan()
        self.assertEqual((offer["model"], offer["calls"], offer["mostCalls"], offer["sent"], offer["listed"]), ("some/model", 1, 2, 2, 3))
        self.assertNotIn("usd", offer)
        self.assertGreater(offer["inputTokens"], 0)
        self.assertEqual(self.start()["state"], "queued")
        sent = self.step()["prompts"][0]
        self.assertIn("划线的话", sent)
        for hidden in ("别人", "==", "[^note-1]", "私下的批注", "自己的注释", "整理稿正文", "没有小结"):
            self.assertNotIn(hidden, sent)
        task, = self.view()["tasks"]
        page = self.body(task["doc"])
        self.assertEqual(task["state"], "done")
        self.assertIn("## 节目总结", page)
        self.assertIn("《第二期》最新", page)
        self.assertIn("**甲线**\n- 第二期\n- 第一期", page)
        self.assertIn("- 02-01 · 第二期 —— 第二期一句话", page)
        self.assertIn("- 没有小结", page)
        self.assertEqual((self.view(self.bob)["pages"], self.view(self.bob)["tasks"]), ([], []))

    def test_a_known_model_has_a_price(self):
        self.episodes()
        self.choose(self.alice, model="anthropic/claude-sonnet-5.5")
        offer = self.plan()
        self.assertTrue(0 < offer["usd"] < offer["mostUsd"])

    def test_a_page_is_no_episode(self):
        self.episodes()
        before = self.call(self.alice, "shelf_facets")
        day = self.call(self.alice, "brief", today=1)
        self.start()
        self.step()
        page = self.view()["pages"][0]["id"]
        self.assertEqual(self.call(self.alice, "shelf_facets"), before)
        after = self.call(self.alice, "brief", today=1)
        self.assertEqual((after["total"], after["unread"]), (day["total"], day["unread"]))
        listed = lambda **data: [item["id"] for item in self.call(self.alice, "shelf", **data)["items"]]
        self.assertNotIn(page, listed())
        self.assertNotIn(page, listed(list="unread", source=SHOW))
        self.assertNotIn(page, listed(category="播客"))
        self.assertIn(page, listed(source=SHOW))
        self.assertEqual(self.call(self.alice, "sources")["items"][0]["count"], 3)
        self.assertNotIn(page, [item["id"] for item in self.call(self.alice, "home")["picks"]])
        self.assertEqual(self.plan(full=True)["listed"], 3)

    def test_what_changed_since_the_offer_is_not_sent(self):
        self.episodes()
        offer = self.plan()
        self.put("第三期", note("第三期一句话", "新的要点"))
        self.refused("terms_changed", self.alice, "digest_start", category="播客", source=SHOW, kind="show", plan=offer["plan"])
        self.start()
        self.put("第四期", note("第四期一句话", "更新的要点"))
        worker = Worker()
        self.assertTrue(digests.step(self.space, worker))
        self.assertEqual((worker.seen, self.view()["tasks"][0]["error"]), ([], "material_changed"))
        self.start()
        self.choose(self.alice, model="other/model")
        self.assertTrue(digests.step(self.space, worker))
        self.assertEqual((worker.seen, self.view()["tasks"][0]["error"]), ([], "model_unavailable"))

    def test_an_update_sends_only_what_is_new_and_a_changed_page_stays(self):
        self.episodes()
        self.start()
        self.step()
        first = self.view()["pages"][0]["id"]
        self.refused("nothing_new", self.alice, "digest_plan", category="播客", source=SHOW, kind="show")
        self.put("第三期", "发布: 2026-03-01\n\n" + note("第三期一句话", "第三期的要点"))
        offer = self.plan()
        self.assertEqual((offer["update"], offer["sent"], offer["replaces"]), (True, 1, True))
        made = self.call(self.alice, "reader", kind="doc", id=first)["rev"]
        self.start()
        sent = self.step()["prompts"][0]
        self.assertIn("原总结", sent)
        self.assertNotIn("第一期的要点", sent)
        page, = self.view()["pages"]
        self.assertNotEqual(page["id"], first)
        # The replaced one is in the trash with its words, and counts as untouched when it is taken back.
        self.call(self.alice, "restore", id=first, rev=made + 1)
        self.assertIn("依据 2 期", self.body(first))
        self.assertEqual(len(self.view()["pages"]), 2)
        self.refused("nothing_new", self.alice, "digest_plan", category="播客", source=SHOW, kind="show")
        self.call(self.alice, "archive", id=first, rev=self.call(self.alice, "reader", kind="doc", id=first)["rev"])
        first = page["id"]
        self.assertEqual(self.call(self.alice, "read", id=first)["title"], SHOW)
        # Once the member has changed the page, no second one is made beside it: they decide first.
        rev = self.call(self.alice, "reader", kind="doc", id=first)["rev"]
        self.call(self.alice, "put", id=first, title="我改过", body=self.body(first) + "\n\n我的话", base=rev, request="mine")
        self.refused("summary_kept", self.alice, "digest_plan", category="播客", source=SHOW, kind="show", full=True)
        self.assertIn("我的话", self.body(first))
        self.assertEqual([page["id"] for page in self.view()["pages"]], [first])
        self.call(self.alice, "archive", id=first, rev=self.call(self.alice, "reader", kind="doc", id=first)["rev"])
        self.start(full=True)
        self.step()
        self.assertNotEqual([page["id"] for page in self.view()["pages"]], [first])
        self.assertEqual(len(self.view()["pages"]), 1)

    def test_meetings_and_topics(self):
        for number in (1, 2):
            self.put(f"议题{number}", note(f"议题{number}一句话", f"议题{number}的要点"), category="会议", source="示例大会")
        where = dict(category="会议", source="示例大会")
        self.assertEqual(self.plan(kind="meeting", **where)["calls"], 2)
        self.start(kind="meeting", **where)
        self.step()
        page = self.view(**where)["pages"][0]
        self.assertEqual((page["kind"], page["title"]), ("meeting", "大会总结：示例大会"))
        # A client that reads or searches it is told what it is about.
        about = dict(kind="meeting", category="会议", source="示例大会")
        self.assertEqual(self.call(self.alice, "read", id=page["id"])["digest"], about)
        self.assertEqual([item["digest"] for item in self.call(self.alice, "search", query="大会总结")["items"]], [about])
        self.assertNotIn("digest", self.call(self.alice, "read", id="d1"))
        shelf, = [item for item in self.call(self.alice, "shelf", source="示例大会")["items"] if item["id"] == page["id"]]
        self.assertTrue(shelf["overview"])
        body = self.body(page["id"])
        self.assertIn("## 大会概览", body)
        self.assertIn("## 分主题看点", body)
        # Written again, the old one goes to the trash with its words; taken back it is still there.
        made = self.call(self.alice, "reader", kind="doc", id=page["id"])["rev"]
        self.start(kind="meeting", **where)
        self.step()
        newer, = self.view(**where)["pages"]
        self.assertNotEqual(newer["id"], page["id"])
        self.call(self.alice, "restore", id=page["id"], rev=made + 1)
        self.assertEqual(self.body(page["id"]), body)
        self.call(self.alice, "archive", id=page["id"], rev=made + 2)
        # One with a star stays where it is.
        self.mark(newer["id"], starred=True)
        self.start(kind="meeting", **where)
        self.step()
        both = [entry["id"] for entry in self.view(**where)["pages"]]
        self.assertEqual((len(both), newer["id"] in both), (2, True))
        for entry in both:
            self.call(self.alice, "archive", id=entry, rev=self.call(self.alice, "reader", kind="doc", id=entry)["rev"])
        self.start(kind="meeting", **where)
        self.step()
        refs = [item["ref"] for item in self.view(**where)["items"]]
        self.refused("material_changed", self.alice, "digest_plan", kind="topic", items=refs[:1], **where)
        for _ in range(2):
            self.start(kind="topic", items=refs, **where)
            self.step()
        self.assertEqual([page["title"] for page in self.view(**where)["pages"]][:2], ["示例专题", "示例专题"])
        self.assertEqual(len(self.view(**where)["pages"]), 3)

    def test_a_stop_goes_on_without_paying_twice_and_can_be_cancelled(self):
        for number in (1, 2):
            self.put(f"议题{number}", note("一句话", "要点"), category="会议", source="示例大会")
        where = dict(category="会议", source="示例大会", kind="meeting")
        asked = []

        def ask(prompt, limit):
            asked.append(prompt)
            if len(asked) == 2:
                raise Failure("model_credit")
            return answers(dict(checks=["overview" if "overview 是" in prompt else "views"]))["answers"][0]
        self.start(**where)
        for turn in range(2):
            def run(task, note):
                try:
                    return writer.write(task["prompts"], task["checks"], ask, "m", 100, saved=task["steps"],
                                        keep=lambda key, value: note(dict(step=key, value=value)))
                except Failure as problem:
                    return dict(error=problem.reason)
            self.assertTrue(digests.step(self.space, Worker(digest=run)))
            if not turn:
                self.assertEqual(self.view(category="会议", source="示例大会")["tasks"][0]["error"], "model_credit")
                self.start(**where)
        self.assertEqual((len(asked), self.view(category="会议", source="示例大会")["tasks"][0]["state"]), (3, "done"))
        key = self.start(kind="topic", items=[item["ref"] for item in self.view(category="会议", source="示例大会")["items"]],
                         category="会议", source="示例大会")["id"]
        self.refused("not_found", self.bob, "digest_cancel", id=key)
        self.call(self.alice, "digest_cancel", id=key)
        self.assertFalse(digests.step(self.space, Worker()))

    def test_unusable_answers_are_asked_once_more_and_then_refused(self):
        replies = iter(["nonsense", OVERVIEW])
        self.assertEqual(writer.write(["p"], ["show"], lambda prompt, limit: next(replies), "m", 1)["answers"], [OVERVIEW])
        with self.assertRaises(Failure):
            writer.write(["p"], ["overview"], lambda prompt, limit: '{"overview": 1', "m", 1)

    def mark(self, key, **fields):
        rev = self.call(self.alice, "reader", kind="doc", id=key)["rev"]
        target = dict(kind="doc", id=key)
        version = self.call(self.alice, "personal_get", target=target)["version"]
        self.count += 1
        self.call(self.alice, "personal_patch", target=target, sourceRev=rev, baseVersion=version, request=f"mark-{self.count}", set=fields)

    def test_a_marked_summary_is_never_replaced(self):
        self.episodes()
        self.start()
        self.step()
        key = self.view()["pages"][0]["id"]
        for fields in (dict(starred=True), dict(starred=False, later=True), dict(later=False, remark="读后感")):
            self.mark(key, **fields)
            self.refused("summary_kept", self.alice, "digest_plan", category="播客", source=SHOW, kind="show", full=True)
        self.mark(key, remark="")
        self.plan(full=True)

    def test_private_sections_of_an_organized_article_are_not_sent(self):
        self.put("整理过的", "**要点一句**\n\n- 公开的要点\n\n*由 m 根据原文整理，可能有误。*\n\n## 我的想法\n\n私下想法\n\n## 原文\n\n原文内容")
        self.start()
        sent = self.step()["prompts"][0]
        self.assertIn("公开的要点", sent)
        self.assertNotIn("私下想法", sent)

    def test_nothing_the_member_wrote_is_sent(self):
        text = unannotated = digests.unannotated(
            "## 本期要点\n\n- 要点^[外层 [内层] 尾巴]甲\n- 备注：私话一\n\n## 我的笔记\n\n私话二\n\n### 小节\n\n私话三\n\n## 整理稿\n\n正文")
        self.assertNotIn("私话", text)
        self.assertNotIn("尾巴", unannotated)
        self.assertIn("要点甲", text)
        self.assertIn("正文", text)

    def test_the_paid_call_is_sent_once(self):
        from packages.episodes import __main__ as stages
        seen = []
        with mock.patch.object(stages.models, "complete", lambda choice, prompt, limit, **more: seen.append(more) or OVERVIEW):
            stages.digests(dict(model=dict(provider="anthropic", model="m"), prompts=["p"], checks=["show"]))
        self.assertTrue(seen[0]["once"])

    def test_an_answer_that_makes_no_page_is_not_kept(self):
        for number in (1, 2):
            self.put(f"议题{number}", note("一句话", "要点"), category="会议", source="示例大会")
        where = dict(category="会议", source="示例大会", kind="meeting")
        self.start(**where)

        def run(task, note):
            for number, answer in enumerate(('{"overview": [], "trends": []}', '{"talks": [], "themes": []}')):
                note(dict(step=str(number) * 64, value=answer))
            return dict(answers=['{"overview": [], "trends": []}', '{"talks": [], "themes": []}'])
        self.assertTrue(digests.step(self.space, Worker(digest=run)))
        self.assertEqual(self.view(category="会议", source="示例大会")["tasks"][0]["error"], "model_answer")
        self.assertEqual(self.steps(), 0)
        self.start(**where)
        self.assertEqual(self.step()["steps"], {})

    def test_steps_go_with_their_task_and_a_rewrite_is_its_own_task(self):
        self.episodes()
        key = self.start()["id"]
        with self.space.transaction() as c:
            c.execute("INSERT INTO digest_steps VALUES(?,?,?)", (key, "a" * 64, "x"))
        self.assertNotEqual(self.start(full=True)["id"], key)
        self.call(self.alice, "digest_cancel", id=key)
        self.assertEqual(self.steps(), 0)

    def test_summaries_and_articles_take_turns(self):
        from packages.foundation import articles
        order = []
        with mock.patch.object(digests, "step", lambda *a: order.append("digest") or True), \
                mock.patch.object(articles, "step", lambda *a: order.append("article") or True):
            for _ in range(8):
                self.space.step(Worker(), "summarize")
        self.assertIn("article", order)
        self.assertIn("digest", order)

    def steps(self):
        with self.space.transaction() as c:
            return c.execute("SELECT count(*) FROM digest_steps").fetchone()[0]

    def test_guests_see_nothing(self):
        guest = self.space.call("join", self.space.call("invite", "owner-token-" + "x" * 32, {"role": "guest"})["invitation"], {})["token"]
        self.refused("read_only", guest, "digests", category="播客", source=SHOW)


if __name__ == "__main__":
    unittest.main()
