"""Labels, collected lists, counts and the daily brief on isolated Team and Cloud workspaces."""
import base64
import hashlib
import json
import secrets
import tempfile
import time
import unittest
from pathlib import Path
from unittest.mock import patch

from packages.foundation import library, subscription_flow
from packages.foundation.workspace import Problem, Workspace, emit
from servers.service import Session

BODY = "---\ntitle: 甲\n---\n# 标题\n\n链接: https://example.invalid/a\n\n![图](attachments/a.png)\n\n第一段**重点**，见[原文](https://example.invalid/b)。\n\n第二段。"


class LibraryCases:
    def setUp(self):
        self.path = Path(self.enterContext(tempfile.TemporaryDirectory())) / "service.sqlite"
        self.token = secrets.token_urlsafe(32)
        self.space = Workspace(self.path, self.mode, owner=self.token, enabled=True)
        self.owner = Session(self.space, self.token)
        self.member = self.join("member")
        self.device = Session(self.space, self.space.call(
            "redeem", self.member("pair")["pairing"], {"label": "iPhone"})["token"])
        self.me = self.member("capabilities")["member"]

    def join(self, role):
        return Session(self.space, self.space.call("join", self.owner("invite", role=role)["invitation"], {})["token"])

    def put(self, key, session=None, body=BODY, base=0, **labels):
        return (session or self.member)("put", id=key, title=key, body=body, base=base,
                                        request=f"{key}-{base}-{len(labels)}", **labels)

    def patch(self, key, kind="doc", **fields):
        target = dict(kind=kind, id=key)
        state, rev = self.member("personal_get", target=target), self.member("reader", **target)["rev"]
        self.member("personal_patch", target=target, sourceRev=rev, baseVersion=state["version"],
                    request=secrets.token_hex(8), set=fields)

    def note(self, key, session=None, count=1):
        session = session or self.member
        page = session("reader", kind="doc", id=key)
        session("reading_save", kind="doc", id=key, rev=page["rev"], version=page["version"], section="body",
                paragraph=0, marks=[dict(section="body", paragraph=n, note="想法") for n in range(count)])

    def job(self, key, owner, summary="## 要点\n\n节目小结。", at=None, request=None, video="abcdefghijk"):
        with self.space.transaction() as db:
            db.execute("INSERT INTO jobs(id,owner,request,payload,state,transcript,summary,created) "
                       "VALUES(?,?,?,?,'done','整理稿正文',?,?)",
                       (key, owner, request or key, json.dumps({"video": video}), summary, at or 1))
            emit(db, owner, "done", key, at=at or int(time.time()))

    def move(self, key, at):
        from packages.foundation.workspace import fingerprint
        with self.space.transaction() as db:
            db.execute("UPDATE audit SET at=? WHERE target=? AND action='put'", (at, fingerprint(key)))

    def ids(self, session=None, **filters):
        return [item["id"] for item in (session or self.device)("shelf", **filters)["items"]]

    def reject(self, code, reason, session, op, **data):
        with self.assertRaises(Problem) as caught:
            session(op, **data)
        self.assertEqual((caught.exception.code, caught.exception.reason), (code, reason))

    def test_rows_name_their_origin_and_the_revision_of_their_text(self):
        self.put("web", body="# 标题\n\n> 引言\n\n原网页：https://example.invalid/page?a=1\n\n正文")
        self.put("late", body="行\n\n" * 20 + "链接：https://example.invalid/late")
        self.put("odd", body="原网页：https://example.invalid/" + "x" * 3000)
        self.put("digest", body="1. 甲\n- 原文链接：https://a.invalid/1\n2. 乙\n- 原文链接：https://a.invalid/2")
        self.put("paid", body="链接：https://a.invalid/episode?id=1&access_token=synthetic")
        self.put("named", body="链接：https://user:synthetic@a.invalid/episode")
        self.job("episode", self.me)
        self.job("broken", self.me, video="not a video")
        rows = {row["id"]: row for row in self.device("shelf")["items"]}
        self.assertEqual({key: row["link"] for key, row in rows.items()}, dict(
            web="https://example.invalid/page?a=1", late="", odd="", digest="", paid="", named="", episode="https://www.youtube.com/watch?v=abcdefghijk", broken=""))
        self.assertNotIn("textRev", rows["episode"])
        # Sharing gives a new revision, and the text stays the one that it was.
        self.member("share", id="web", rev=1, scope="member", members=[self.owner("capabilities")["member"]])
        row = next(row for row in self.device("shelf")["items"] if row["id"] == "web")
        self.assertEqual((row["rev"], row["textRev"]), (2, 1))
        # Another account sees the address of what it may read, which the text itself names, and none of the others.
        theirs = {row["id"]: row["link"] for row in self.owner("shelf")["items"]}
        self.assertEqual(theirs, dict(web="https://example.invalid/page?a=1"))
        self.assertIn(theirs["web"], self.owner("reader", kind="doc", id="web")["body"])
        self.put("web", body="改过", base=2)
        row = next(row for row in self.device("shelf")["items"] if row["id"] == "web")
        self.assertEqual((row["rev"], row["textRev"], row["link"]), (3, 3, ""))

    def test_hostile_texts_do_not_hold_up_the_list(self):
        for text in ("[" * 6000, "[[" * 3000, "![" * 3000, "[](" * 2000, "![](" * 1500):
            start = time.process_time()
            library._excerpt(text)
            self.assertLess(time.process_time() - start, 0.15, text[:4])

    def test_rows_carry_labels_excerpt_and_personal_state(self):
        self.put("a", category="论文", source="arXiv")
        self.patch("a", starred=True, read=True)
        self.note("a", count=2)
        self.job("episode", self.me)
        rows = {item["id"]: item for item in self.device("shelf")["items"]}
        self.assertEqual({k: v for k, v in rows["a"].items() if k not in ("updated", "rev")}, dict(
            kind="doc", id="a", title="a", owner=self.me, shared=False, category="论文", source="arXiv",
            summary="第一段重点，见原文。 第二段。", read=True, starred=True, later=False, notes=2, personal=1,
            link="https://example.invalid/a", textRev=1, size=len(BODY.encode())))
        self.assertEqual((rows["episode"]["category"], rows["episode"]["summary"]), ("播客", "节目小结。"))

    def test_old_client_edit_keeps_labels_and_empty_text_clears_them(self):
        self.put("a", category="剪藏", source="某站")
        self.put("a", base=1, body="改稿")
        row, = self.device("shelf")["items"]
        self.assertEqual((row["category"], row["source"], row["summary"]), ("剪藏", "某站", "改稿"))
        self.put("a", base=2, category="")
        row, = self.device("shelf")["items"]
        self.assertEqual((row["category"], row["source"]), ("", "某站"))
        for bad in (dict(category="投资"), dict(source="x" * 201), dict(source="a\nb"), dict(source=None), dict(tag="x")):
            self.reject(400, "invalid_request", self.member, "put", id="b", title="b", body="b", base=0, request="b", **bad)
        self.assertEqual(self.ids(), ["a"])

    def test_excerpt_leaves_out_markup(self):
        for text, words in (("![[图.png|300]]\n\n正文~~旧~~", "正文旧"), ("```py\na\n\nb\n```\n\n后", "后"), ("见[[库/篇|名]]和[[乙]]", "见名和乙"),
                            ("~~~\na", ""), ("甲\n```\nx", "甲"), ("用 `a` 和 ~~b~~", "用 a 和 b")):
            self.assertEqual(library._excerpt(text), words, text)

    def test_label_changes_nothing_but_the_label(self):
        self.put("a")
        self.note("a")
        rev = self.member("read", id="a")["rev"]
        self.member("share", id="a", rev=rev, scope="member", members=[self.owner("capabilities")["member"]])
        before = self.member("shelf")["items"][0]
        # A full-width space is common in Chinese names.
        saved = self.member("label", id="a", category="论文", source="某某　周刊 ")
        self.assertEqual(saved, dict(id="a", category="论文", source="某某　周刊"))
        after = self.member("shelf")["items"][0]
        self.assertEqual(after, dict(before, category="论文", source="某某　周刊"))
        self.assertTrue(after["shared"])
        self.assertEqual(self.owner("read", id="a")["rev"], after["rev"])
        self.reject(404, "not_found", self.owner, "label", id="a", category="论文", source="")
        self.reject(404, "not_found", self.member, "label", id="b", category="论文", source="")
        self.reject(403, "read_only", self.join("guest"), "label", id="a", category="论文", source="")
        for bad in (dict(category="投资", source=""), dict(category="", source="a\nb"), dict(category="", source="长" * 201),
                    dict(category="")):
            self.reject(400, "invalid_request", self.member, "label", id="a", **bad)
        self.member("archive", id="a", rev=after["rev"])
        self.reject(404, "not_found", self.member, "label", id="a", category="", source="")

    def test_filters_combine_and_page_without_loss(self):
        for n in range(205):
            self.put(f"d{n:03}", category="信息" if n % 2 else "论文", source=f"源{n % 4}", body="正文")
        found, after = [], ""
        while after is not None:
            page = self.device("shelf", category="信息", source="源1", after=after)
            found += page["items"]
            after = page["next"]
        self.assertEqual(len({item["id"] for item in found}), len(found))
        self.assertEqual({item["id"] for item in found}, {f"d{n:03}" for n in range(1, 205, 4)})
        whole, after = [], ""
        while after is not None:
            page = self.device("shelf", after=after)
            whole += page["items"]
            after = page["next"]
        self.assertEqual((len(whole), len({item["id"] for item in whole})), (205, 205))
        self.assertEqual(self.ids(category="none"), [])
        self.assertEqual(self.ids(category="信息", query="d007"), ["d007"])

    def test_lists_follow_the_member_and_the_current_text(self):
        for key in "abc":
            self.put(key)
        self.patch("a", starred=True)
        self.patch("b", later=True, read=True)
        self.note("c")
        lists = {name: self.ids(list=name) for name in library.LISTS}
        self.assertEqual({name: sorted(found) for name, found in lists.items()},
                         dict(starred=["a"], later=["b"], unread=["a", "c"], notes=["c"], recent=["c"]))
        self.assertEqual(self.device("shelf_facets")["lists"], dict(starred=1, later=1, unread=2, notes=1))
        self.patch("a", starred=False)
        self.assertEqual(self.ids(list="starred"), [])
        # The paragraph numbers of the old text do not apply to the new one.
        self.put("c", base=1, body="改稿")
        self.assertEqual(self.ids(list="notes"), [])

    def test_a_remark_alone_shows_in_the_version(self):
        self.put("a")
        self.assertEqual([row["personal"] for row in self.device("shelf")["items"]], [0])
        self.patch("a", remark="读后感")
        row, = self.device("shelf")["items"]
        self.assertEqual((row["personal"], row["notes"]), (1, 0))
        self.assertEqual(self.device("personal_get", target=dict(kind="doc", id="a"))["version"], row["personal"])

    def test_sharing_hides_the_source_and_every_personal_state(self):
        doc = self.put("a", category="信息", source="我的私人订阅")
        self.patch("a", starred=True, read=True)
        self.note("a")
        other, guest = self.join("member"), self.join("guest")
        self.member("share", id="a", rev=doc["rev"], scope="member",
                    members=[session("capabilities")["member"] for session in (other, guest)])
        mine, = self.device("shelf", owned="mine")["items"]
        self.assertEqual((mine["shared"], mine["notes"], mine["source"]), (True, 1, "我的私人订阅"))
        self.assertEqual(mine["personal"], 1)
        for session in (other, guest):
            row, = session("shelf", owned="others")["items"]
            self.assertEqual((row["owner"], row["category"], row["source"], row["starred"], row["read"], row["notes"], row["personal"]),
                             (self.me, "信息", "", False, False, 0, 0))
            self.assertEqual(session("shelf", source="我的私人订阅")["items"], [])
            self.assertEqual(session("reader", kind="doc", id="a")["labels"], dict(category="信息", source=""))
            self.assertEqual(session("shelf", owned="mine")["items"], [])
            self.assertNotIn("我的私人订阅", json.dumps([session("shelf_facets"), session("brief", today=1)], ensure_ascii=False))
        self.reject(403, "read_only", guest, "shelf", list="starred")
        self.assertNotIn("lists", guest("shelf_facets"))
        self.assertEqual(self.ids(self.owner), [])
        self.member("share", id="a", rev=mine["rev"], scope="private")
        for session in (other, guest):
            self.assertEqual(session("shelf_facets")["total"], 0)
            self.assertEqual(session("brief", today=1)["items"], [])

    def test_facets_count_only_visible_materials(self):
        self.put("a", category="论文", source="arXiv")
        self.put("b", category="信息", source="甲")
        self.put("c", category="信息", source="甲")
        self.put("d")
        doc = self.put("gone", category="报告", source="乙")
        self.member("archive", id="gone", rev=doc["rev"])
        self.job("episode", self.me)
        self.put("private", self.owner, category="会议", source="丙")
        facets = self.device("shelf_facets")
        self.assertEqual((facets["total"], facets["mine"]), (5, 5))
        self.assertEqual(facets["categories"], [dict(name=n, count=c, unread=c) for n, c in
                                                (("播客", 1), ("信息", 2), ("论文", 1), ("", 1))])
        self.assertEqual(facets["sources"], [dict(name="甲", count=2), dict(name="arXiv", count=1)])
        self.assertEqual(self.ids(category="none"), ["d"])

    def test_brief_takes_turns_between_sources_and_skips_what_was_read(self):
        now = int(time.time())
        for n in range(6):
            self.put(f"busy{n}", category="信息", source="高产源")
            self.move(f"busy{n}", now - n)
        self.put("paper", category="论文", source="arXiv")
        self.move("paper", now - 50)
        self.put("old", category="论文", source="arXiv")
        self.move("old", now - 90000)
        self.put("read", category="剪藏")
        self.patch("read", read=True)
        self.job("episode", self.me, at=now - 60)
        brief = self.device("brief", today=now - 3600)
        self.assertEqual([item["id"] for item in brief["items"]], ["busy0", "paper", "episode"])
        self.assertEqual(brief["items"][0]["points"], [])
        self.assertEqual((brief["total"], brief["unread"], brief["edition"]), (9, 8, None))
        self.put("issue", category="简报")
        brief = self.device("brief", today=now - 3600)
        self.assertEqual((brief["edition"]["id"], brief["total"]), ("issue", 9))
        self.assertNotIn("issue", [item["id"] for item in brief["items"]])
        self.assertEqual(self.device("brief", today=now + 60),
                         dict(today=now + 60, total=0, unread=0, items=[], edition=None))
        for bad in ({}, dict(today=0), dict(today=True), dict(today=1, x=1)):
            self.reject(400, "invalid_request", self.device, "brief", **bad)

    def test_sources_list_what_each_brought_newest_first(self):
        now = int(time.time())
        for key, source, age in (("a", "源甲", 90), ("b", "源甲", 30), ("c", "源乙", 10), ("d", "", 1)):
            self.put(key, category="信息" if source else "随手记", source=source)
            self.move(key, now - age)
        self.patch("a", read=True)
        items = self.device("sources")["items"]
        self.assertEqual([(item["name"], item["count"], item["unread"], item["latest"]["id"]) for item in items],
                         [("源乙", 1, 1, "c"), ("源甲", 2, 1, "b")])
        self.reject(400, "invalid_request", self.device, "sources", x=1)
        self.reject(403, "read_only", self.join("guest"), "sources")

    def test_points_come_from_lists_in_the_text_only(self):
        from packages.foundation import library
        now = int(time.time())
        self.put("a", body="---\ntags:\n  - AI\n---\n```yaml\n- name: x\n```\n- - -\n- [ ] 待办\n- 要点", category="信息", source="源")
        self.move("a", now)
        self.assertEqual(self.device("brief", today=now - 60)["items"][0]["points"], ["待办", "要点"])

    def test_series_name_the_shows_and_conferences_of_the_reader(self):
        now = int(time.time())
        for key, category, source, age in (("a", "播客", "节目甲", 90), ("b", "播客", "节目甲", 10), ("c", "会议", "示例大会 2026", 50), ("d", "信息", "信息源", 1)):
            self.put(key, category=category, source=source)
            self.move(key, now - age)
        self.assertEqual(self.device("shelf_facets")["series"], [
            dict(category="播客", name="节目甲", count=2, updated=now - 10), dict(category="会议", name="示例大会 2026", count=1, updated=now - 50)])
        self.assertEqual(self.owner("shelf_facets")["series"], [])

    def test_related_materials_share_words_and_say_which(self):
        def put(key, title, body, session=None, **labels):
            return (session or self.member)("put", id=key, title=title, body=body, base=0, request=key, **labels)
        put("focus", "数据中心的电力瓶颈", "数据中心正在争夺稳定的电力，Transformer 训练也受影响。")
        put("power", "电网如何接入新的数据中心", "接入周期很长。")
        put("latin", "Transformer 十年", "一种模型结构。")
        put("chance", "散步", "今天的天气很稳定。")
        put("issue", "数据中心简报", "数据中心的电力。", category="简报")
        put("foreign", "数据中心的秘密", "数据中心的电力。", session=self.owner)
        found = self.device("related", kind="doc", id="focus")["items"]
        self.assertEqual([item["id"] for item in found], ["power", "latin"])
        self.assertIn("数据中心", found[0]["words"][0])
        self.assertEqual(found[1]["words"], ["transformer"])
        self.assertNotIn("text", found[0])
        self.assertTrue(found[0]["summary"].startswith("接入周期"))
        self.job("episode", self.me, summary="这一期谈数据中心的电力瓶颈。")
        self.assertIn(("job", "episode"), [(item["kind"], item["id"]) for item in self.device("related", kind="doc", id="focus")["items"]])
        self.reject(404, "not_found", self.member, "related", kind="doc", id="foreign")
        for bad in ({}, dict(kind="x", id="focus"), dict(kind="doc", id=1), dict(kind="doc", id="focus", x=1)):
            self.reject(400, "invalid_request", self.device, "related", **bad)

    def test_chance_is_no_relation(self):
        for key, title, body in (("focus", "RAG 检索增强", "我们可以看到一个例子。https://mp.example.invalid/s/abc"),
                                 ("inside", "Storage", "Storage prices"), ("words", "散步", "今天我们去了一个地方，可以散步。"),
                                 ("address", "另一篇", "https://mp.example.invalid/s/def"), ("header", "再一篇", "---\ntags: rag\n---\n正文")):
            self.put(key, body=body)
            self.member("put", id=key, title=title, body=body, base=1, request="t" + key)
        self.assertEqual(self.device("related", kind="doc", id="focus")["items"], [])

    def related_to(self, title, body, *others):
        self.member("put", id="focus", title=title, body=body, base=0, request="focus")
        for number, (name, text) in enumerate(others):
            self.member("put", id=str(number), title=name, body=text, base=0, request=str(number))
        return {item["title"]: item["words"] for item in self.device("related", kind="doc", id="focus")["items"]}

    def test_filler_words_are_no_relation(self):
        self.assertEqual(self.related_to(
            "Nuclear plants", "Some would say it's before the grid, which couldn't wait. The module has multiple parts.",
            ("Sourdough", "Which flour would you use before baking? It couldn't be easier. A module with multiple parts."),
            ("马拉松", "公司公布了市场数据，增长超过预期。")), {})
        self.member("put", id="focus", title="台积电", body="公司公布了市场数据，增长超过预期。", base=1, request="again")
        self.assertEqual(self.device("related", kind="doc", id="focus")["items"], [])

    def test_a_subject_of_many_materials_is_still_one(self):
        others = [(f"数据中心观察 {number}", "短文") for number in range(6)] + [(f"散文 {number}", "天气") for number in range(12)]
        self.assertEqual(len(self.related_to("数据中心选址", "正文", *others)), 5)

    def test_words_with_function_characters_stay_whole(self):
        self.assertEqual(self.related_to("成都的城市规划", "正文", ("首次到成都", "游记"), ("成衣", "都好")), {"首次到成都": ["成都"]})

    def test_a_greeting_is_no_subject(self):
        greeting = "本节目由某某科技赞助播出，欢迎在各大平台订阅并留下您的评论。"
        self.assertEqual(self.related_to("咖啡烘焙入门", greeting + "聊聊咖啡烘焙。", ("围棋", greeting), ("咖啡烘焙机", "选购")),
                         {"咖啡烘焙机": ["咖啡烘焙"]})

    def test_comparing_needs_no_write(self):
        self.put("focus")
        with patch.object(self.space, "transaction", side_effect=AssertionError("a write")):
            self.assertEqual(self.device("related", kind="doc", id="focus")["items"], [])

    def test_two_characters_have_to_be_in_both_titles(self):
        self.assertEqual(self.related_to("城市里的观鸟指南", "咖啡馆的窗外也能看鸟。", ("北宋汴京的夜市", "城市的灯火。"), ("手冲咖啡", "水温。")), {})

    def test_common_characters_inside_names(self):
        self.assertEqual(self.related_to("公司法与维也纳、第一性原理", "这周重读百年孤独与拉丁美洲文学。",
            ("新公司法解读", "正文"), ("维也纳三日", "正文"), ("第一性原理", "正文"), ("百年孤独与拉丁美洲文学", "正文"), ("某公司", "正文")),
            {"新公司法解读": ["公司法"], "维也纳三日": ["维也纳"], "第一性原理": ["第一性原理"], "百年孤独与拉丁美洲文学": ["百年孤独与拉丁美洲文学"]})

    def test_other_alphabets_and_long_headers(self):
        header = "---\nnotes: " + "x" * 3000 + "\n---\n"
        self.assertEqual(self.related_to("Квантовая физика", "正文", ("Физика: квантовая", header + "Schrödinger")),
                         {"Физика: квантовая": ["квантовая", "физика"]})
        self.assertEqual(self.device("related", kind="doc", id="focus")["items"][0]["summary"], "Schrödinger")

    def test_pinned_sources_are_kept_for_every_device(self):
        me = dict(target=dict(kind="preferences"))
        self.member("personal_patch", **me, baseVersion=0, request="look", set=dict(appearance=dict(theme="pine")), remove=[])
        saved = self.device("personal_patch", **me, baseVersion=1, request="pins", set=dict(pins=["节目甲", "来源乙"]), remove=[])
        self.assertEqual(self.member("personal_get", **me), dict(version=saved["version"], fields=dict(appearance=dict(theme="pine"), pins=["节目甲", "来源乙"])))
        self.assertEqual(self.owner("personal_get", **me)["fields"], {})
        for bad in ("a", [""], ["a", "a"], [1], ["x" * 201], [str(n) for n in range(51)]):
            self.reject(400, "invalid_request", self.member, "personal_patch", **me, baseVersion=2, request="bad", set=dict(pins=bad), remove=[])

    def test_a_day_is_marked_as_read_at_once(self):
        for key in "abc":
            self.put(key)
        self.owner("put", id="foreign", title="别人的", body="正文", base=0, request="f")
        target = dict(kind="doc", id="a")
        rev = self.member("personal_get", target=target)["rev"]
        self.member("personal_patch", target=target, sourceRev=rev, baseVersion=0, request="star", set=dict(starred=True, tags=["标签"]), remove=[])
        items = [dict(kind="doc", id=key) for key in ("a", "b", "foreign", "gone")]
        self.assertEqual(self.device("mark_read", items=items), dict(marked=2))
        self.assertEqual(self.member("mark_read", items=items), dict(marked=0))
        state = self.member("personal_get", target=target)
        self.assertEqual((state["version"], state["fields"]), (2, dict(starred=True, tags=["标签"], read=True)))
        self.assertEqual({item["id"]: item["read"] for item in self.member("shelf")["items"]}, dict(a=True, b=True, c=False))
        for bad in ([], items * 26, ["a"], [dict(kind="x", id="a")], [dict(kind="doc", id=1)], None):
            self.reject(400, "invalid_request", self.member, "mark_read", items=bad)
        self.reject(403, "read_only", self.join("guest"), "mark_read", items=items)

    def test_orders_page_without_loss(self):
        now = int(time.time())
        names = ["张三", "beta", "Alpha", "李四", "阿明"]
        for n, name in enumerate(names):
            self.member("put", id=f"n{n}", title=name, body="正文", base=0, request=f"n{n}")
            self.move(f"n{n}", now - n)
        self.assertEqual([item["title"] for item in self.device("shelf", sort="title")["items"]], ["Alpha", "beta", "阿明", "李四", "张三"])
        self.patch("n0", read=True)
        self.assertEqual(self.ids(sort="unread"), ["n1", "n2", "n3", "n4", "n0"])
        self.assertEqual(self.device("shelf_facets")["categories"], [dict(name="", count=5, unread=4)])
        self.assertNotIn("major", self.device("shelf")["items"][0])
        for n in range(200):
            self.put(f"m{n:03}", body="正文")
        for sort in library.SORTS:
            found, after = [], ""
            while after is not None:
                page = self.device("shelf", sort=sort, after=after)
                found += [item["id"] for item in page["items"]]
                after = page["next"]
            self.assertEqual((len(found), len(set(found))), (205, 205), sort)
        # A place in one order means nothing in another.
        self.reject(400, "invalid_request", self.device, "shelf", sort="title", after=self.device("shelf")["next"])
        self.reject(403, "read_only", self.join("guest"), "shelf", sort="title")

    def test_the_first_page_resumes_and_recommends(self):
        now = int(time.time())
        text = "\n\n".join(f"第 {n} 段。" for n in range(10))
        self.assertEqual(self.device("home"), dict(picks=[], recent=[], resume=None))
        for n, (key, category, source) in enumerate((("liked", "信息", "常读"), ("liked2", "信息", "常读"), ("done", "信息", "常读"), ("other", "论文", "乙"),
                                                     ("rare", "剪藏", "丙"), ("left", "论文", "乙"), ("note", "随手记", ""), ("report", "报告", ""))):
            self.put(key, category=category, source=source, body=text)
            self.move(key, now - n)
        self.patch("done", read=True, starred=True)
        page = self.member("reader", kind="doc", id="left")
        self.member("reading_save", kind="doc", id="left", rev=page["rev"], version=0, section="body", paragraph=4, marks=[])
        home = self.device("home")
        self.assertEqual((home["resume"]["id"], home["resume"]["progress"]), ("left", 0.5))
        self.assertEqual([(item["id"], item["reason"]) for item in home["picks"]],
                         [("liked", "给这个来源加过星标"), ("other", "最近更新"), ("rare", "还没有读过这个来源")])
        self.assertEqual((self.ids(list="recent"), [item["id"] for item in home["recent"]]), (["left"], ["left"]))
        passed = [dict(kind="doc", id=item["id"]) for item in home["picks"]]
        self.assertEqual([item["id"] for item in self.device("home", passed=passed)["picks"]], ["liked2"])
        # A finished article is not one to go on with.
        self.patch("left", read=True)
        self.assertIsNone(self.device("home")["resume"])
        friend = self.join("member")
        doc = self.put("gift", friend, category="会议", source="朋友的来源")
        friend("share", id="gift", rev=doc["rev"], scope="member", members=[self.me])
        gift = next(item for item in self.device("home")["picks"] if item["id"] == "gift")
        self.assertEqual((gift["reason"], gift["source"]), ("最近分享给你", ""))
        self.reject(403, "read_only", self.join("guest"), "home")
        for bad in (dict(x=1), dict(passed={}), dict(passed=[dict(kind="doc")])):
            self.reject(400, "invalid_request", self.device, "home", **bad)

    def test_a_visit_says_what_is_new_since_the_last_one(self):
        self.put("old")
        self.assertEqual(self.device("visit"), dict(since=None, count=0))
        self.assertEqual(self.device("visit"), dict(since=None, count=0))
        first = int(time.time())
        with patch("packages.foundation.workspace.time.time", return_value=first + 60):
            self.put("soon")
        with patch("packages.foundation.workspace.time.time", return_value=first + 4000):
            self.put("new")
            self.job("episode", self.me, at=first + 4000)
            answer = self.device("visit")
            self.assertTrue(first - 2 <= answer["since"] <= first)
            self.assertEqual(answer["count"], 3)
        # The visit lasts while the device keeps asking, and its beginning stays.
        with patch("packages.foundation.workspace.time.time", return_value=first + 5000):
            self.assertEqual(self.device("visit"), answer)
        with patch("packages.foundation.workspace.time.time", return_value=first + 6500):
            self.assertEqual(self.device("visit"), answer)
            # Another way in has its own visits.
            self.assertEqual(self.member("visit"), dict(since=None, count=0))
        with patch("packages.foundation.workspace.time.time", return_value=first + 9000):
            self.assertEqual(self.device("visit"), dict(since=first + 6500, count=0))
        self.reject(400, "invalid_request", self.device, "visit", x=1)
        self.reject(403, "read_only", self.join("guest"), "visit")
        # Nothing stays of a device that is gone.
        self.member("unpair", id=self.member("devices")["items"][0]["id"])
        self.member("visit")
        with self.space.transaction() as db:
            self.assertEqual([row["device"] for row in db.execute("SELECT device FROM visits")], [""])

    def test_rows_say_how_large_they_are(self):
        raw = b"x" * 5000
        self.put("a", body="文字", attachments=[dict(name="a.png", data=base64.b64encode(raw).decode(), sha256=hashlib.sha256(raw).hexdigest())])
        self.job("j", self.me, summary="小结")
        self.assertEqual({item["id"]: item["size"] for item in self.device("shelf")["items"]}, dict(a=5006, j=len("整理稿正文小结".encode())))

    def test_invalid_filters(self):
        for bad in (dict(category="投资"), dict(owned="all"), dict(list="tags"), dict(source=1), dict(sort="x"), dict(list=["a"])):
            self.reject(400, "invalid_request", self.device, "shelf", **bad)
        self.reject(400, "invalid_request", self.device, "shelf_facets", x=1)

    def test_capabilities_and_revoked_device(self):
        everything = dict(version=1, labels=True, filters=True, lists=True, brief=True, related=True, series=True, folding=True, pins=True, markRead=True, sources=True, home=True, lookBack=True, visits=True, sizes=True)
        for session in (self.owner, self.member, self.device):
            self.assertEqual(session("capabilities")["library"], everything)
        self.assertEqual(self.join("guest")("capabilities")["library"], dict(everything, labels=False, lists=False, folding=False, pins=False, markRead=False, sources=False, home=False, lookBack=False, visits=False))
        self.member("unpair", id=self.member("devices")["items"][0]["id"])
        for op, data in (("shelf", {}), ("shelf_facets", {}), ("brief", dict(today=1))):
            self.reject(403, "access_denied", self.device, op, **data)

    def test_subscriptions_label_new_and_existing_results(self):
        article, video = "https://site.example.invalid/story", "https://www.youtube.com/watch?v=aBcDeFg1234"
        feeds = {"信息源": [article], "播客源": [video]}
        def discover(url):
            return [dict(url=item, guid=item, title="条目", published="2026-12-01T00:00:00+00:00")
                    for item in feeds["播客源" if "pod" in url else "信息源"]]
        with (patch.object(subscription_flow.fetch, "discover", side_effect=discover),
              patch.object(subscription_flow.fetch, "article", return_value=("条目", "订阅正文"))):
            keys = [self.member("subscription_save", name=name, kind=kind, group="", url=url)["id"] for name, kind, url in
                    (("信息源", "info", "https://a.example.invalid/info"), ("播客源", "podcast", "https://a.example.invalid/pod"))]
            inbox = self.member("subscription_check", ids=keys)
            plan = self.member("subscription_plan", version=inbox["version"], selected=[i["id"] for i in inbox["items"]],
                               ignore=[], restore=[], allowAudio=False)
            self.member("subscription_confirm", plan=plan["plan"])
            receipt = self.member("subscription_start", plan=plan["plan"])
        document, job = receipt["documents"][0], receipt["jobs"][0]["id"]
        with self.space.transaction() as db:
            db.execute("UPDATE jobs SET state='done',summary='小结' WHERE id=?", (job,))
        expected = {document: ("信息", "信息源"), job: ("播客", "播客源")}
        found = lambda: {i["id"]: (i["category"], i["source"]) for i in self.device("shelf")["items"]}
        self.assertEqual(found(), expected)
        # A database from before labels gains them at the next start.
        with self.space.transaction() as db:
            db.execute("DROP TABLE material_labels")
        self.space = Workspace(self.path, self.mode, enabled=True)
        self.device.workspace = self.member.workspace = self.space
        self.assertEqual(found(), expected)
        self.put(document, base=1, category="", source="")
        Workspace(self.path, self.mode, enabled=True)
        self.assertEqual(found()[document], ("", ""))


class TeamLibraryTests(LibraryCases, unittest.TestCase):
    mode = "team"


class CloudLibraryTests(LibraryCases, unittest.TestCase):
    mode = "cloud"


if __name__ == "__main__":
    unittest.main()
