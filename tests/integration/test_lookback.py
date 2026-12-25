"""What 「复盘」 counts, lists and looks up, on isolated Team and Cloud workspaces."""
import time
import unittest

from packages.foundation import lookback
from test_library import LibraryCases


class LookBackCases:
    # The helpers without the tests of the shelf.
    setUp, join, put, patch, note, job, move, ids, reject = (LibraryCases.__dict__[name] for name in (
        "setUp", "join", "put", "patch", "note", "job", "move", "ids", "reject"))

    def mark(self, key, name, quote, note="", kind="doc", section="body"):
        target = dict(kind=kind, id=key)
        page, state = self.member("reader", **target), self.member("personal_get", target=target)
        from packages.foundation import reading
        for index, part in enumerate(reading.paragraphs(page[section])):
            if quote in part:
                start = part.index(quote)
                break
        self.member("personal_patch", target=target, sourceRev=page["rev"], baseVersion=state["version"], request=f"{key}-{name}",
                    set=dict(marksByID={name: dict(section=section, paragraph=index, start=start, end=start + len(quote), quote=quote, note=note)}), remove=[])

    def test_the_week_and_earlier_highlights(self):
        empty = dict(read=0, marked=0, top=None, common=[], quotes=[], topics=0)
        self.assertEqual(self.device("look_back"), empty)
        self.put("a", body="甲一。\n\n甲二。\n\n甲三。\n\n甲四。", category="论文", source="arXiv")
        self.put("b", body="乙一。\n\n乙二。")
        self.patch("a", tags=["电网", "机房"])
        self.patch("b", tags=["电网"])
        for n, words in enumerate(("甲一", "甲二", "甲三")):
            self.mark("a", f"m{n}", words, "想法" if n == 1 else "")
        self.assertIsNone(self.device("look_back")["top"])  # three highlights say little
        self.mark("b", "m", "乙一")
        self.note("b", count=2)
        found = self.device("look_back")
        self.assertEqual({name: found[name] for name in ("read", "marked", "top", "common", "topics")}, dict(
            read=1, marked=4, top=dict(name="电网", count=4), common=[dict(name="电网", count=6), dict(name="机房", count=3)], topics=2))
        self.assertEqual(len(found["quotes"]), 4)
        self.assertEqual(found["quotes"], self.device("look_back")["quotes"])
        # What was marked long ago comes first.
        with self.space.transaction() as db:
            db.execute("UPDATE exact_marks SET updated=100 WHERE resource='a'")
        found = self.device("look_back")
        self.assertEqual((found["marked"], found["top"]), (1, None))
        self.assertTrue(found["quotes"][0]["at"] <= 100)
        self.assertEqual(self.owner("look_back"), empty)

    def test_notes_are_listed_by_material(self):
        self.put("a", body="甲一。\n\n甲二。")
        self.put("b", body="乙一。\n\n乙二。")
        self.put("c")
        self.put("plain")
        self.mark("a", "m1", "甲二", "想法")
        self.mark("a", "m2", "甲一")
        self.note("b")
        self.patch("c", remark="  读后感  ", tags=["话题"])
        self.patch("a", tags=["话题"])
        with self.space.transaction() as db:
            db.execute("UPDATE exact_marks SET updated=? WHERE resource='a'", (int(time.time()) + 9,))
        found = self.device("noted")
        self.assertEqual((found["articles"], found["marks"], found["next"]), (3, 3, None))
        rows = {item["id"]: item for item in found["items"]}
        self.assertEqual(found["items"][0]["id"], "a")
        self.assertEqual([(mark["quote"], mark["note"], mark["paragraph"]) for mark in rows["a"]["marks"]], [("甲一", "", 0), ("甲二", "想法", 1)])
        self.assertEqual([(mark["quote"], mark["note"]) for mark in rows["b"]["marks"]], [("乙一。", "想法")])
        self.assertEqual((rows["c"]["remark"], rows["c"]["marks"]), ("读后感", []))
        noted = {item["id"]: len(item["marks"]) for item in self.device("noted", remarked=True)["items"]}
        self.assertEqual(noted, dict(a=1, b=1, c=0))
        self.assertEqual([item["id"] for item in self.device("noted", tag="话题")["items"]], ["a"])
        # Words that somebody else took out of an article do not come back.
        self.put("mine", body="别人的原话。\n\n其他。", session=self.owner)
        self.owner("share", id="mine", rev=1, scope="member", members=[self.me])
        self.mark("mine", "m", "别人的原话", "记下")
        self.owner("put", id="mine", title="mine", body="改过了。", base=2, request="cut")
        if "mine" not in self.ids():
            self.owner("share", id="mine", rev=3, scope="member", members=[self.me])
        row = next(item for item in self.device("noted")["items"] if item["id"] == "mine")
        self.assertEqual([(mark["quote"], mark["note"]) for mark in row["marks"]], [("", "记下")])
        for bad in (dict(after=1), dict(tag=1), dict(remarked=1), dict(x=1)):
            self.reject(400, "invalid_request", self.device, "noted", **bad)

    def test_notes_page_without_loss(self):
        for n in range(45):
            self.put(f"n{n:02}", body="一段。")
            self.note(f"n{n:02}")
        seen, after = [], None
        while True:
            page = self.device("noted", **({"after": after} if after else {}))
            seen += [item["id"] for item in page["items"]]
            after = page["next"]
            if not after:
                break
        self.assertEqual(sorted(seen), [f"n{n:02}" for n in range(45)])

    def test_topics_are_counted_and_merged(self):
        self.put("a")
        self.put("b")
        self.put("old")
        self.patch("a", tags=["储能", "GPU"])
        self.patch("b", tags=["储能技术", "储能", "Ｇpu"])
        self.patch("old", tags=["储能技术", "GPU"])
        self.move("old", 100)
        found = self.device("topics")
        self.assertEqual([(topic["name"], topic["count"], topic["fresh"], topic["kind"]) for topic in found["topics"]],
                         [("GPU", 2, 1, "技术"), ("储能", 2, 2, "技术"), ("储能技术", 2, 1, "技术"), ("Ｇpu", 1, 1, "技术")])
        self.assertEqual(found["alike"], [dict(one="储能", other="储能技术"), dict(one="GPU", other="Ｇpu")])
        self.assertEqual(self.device("topics", beside="GPU"), dict(count=2, beside=[dict(name="储能", count=1), dict(name="储能技术", count=1)]))
        self.assertEqual(self.ids(tag="储能技术"), ["b", "old"])
        choice = dict(topics=dict(kinds={"储能": "商业"}, apart=["GPU\nＧpu"]))
        self.member("personal_patch", target=dict(kind="preferences"), baseVersion=0, request="kinds", set=choice, remove=[])
        found = self.device("topics")
        self.assertEqual((found["topics"][1]["kind"], [pair["one"] for pair in found["alike"]]), ("商业", ["储能"]))
        version = self.member("personal_get", target=dict(kind="doc", id="b"))["version"]
        merged = self.member("topic_merge", gone="储能技术", into="储能")
        state = self.member("personal_get", target=dict(kind="doc", id="b"))
        self.assertEqual((state["fields"]["tags"], state["version"]), (["储能", "Ｇpu"], version + 1))
        self.assertEqual({item["id"]: item["tags"] for item in merged["items"]}, dict(b=["储能技术", "储能", "Ｇpu"], old=["储能技术", "GPU"]))
        # What was tagged anew in the meantime stays.
        self.patch("old", tags=["别的"])
        self.assertEqual(self.member("topic_restore", gone="储能技术", into="储能", items=merged["items"]), dict(restored=1))
        tags = {key: self.member("personal_get", target=dict(kind="doc", id=key))["fields"]["tags"] for key in ("a", "b", "old")}
        self.assertEqual(tags, dict(a=["储能", "GPU"], b=["储能技术", "储能", "Ｇpu"], old=["别的"]))
        for bad in (dict(gone="a", into="a"), dict(gone="", into="a"), dict(gone="a")):
            self.reject(400, "invalid_request", self.member, "topic_merge", **bad)
        for bad in (dict(kinds={"a": "其他"}), dict(apart=["a"]), dict(x=1), []):
            self.reject(400, "invalid_request", self.member, "personal_patch", target=dict(kind="preferences"), baseVersion=1, request="bad", set=dict(topics=bad), remove=[])

    def test_paragraphs_for_a_question(self):
        self.put("grid", body="# 标题\n\n电网接入要排队两年，这是新建机房最慢的一步。\n\n天气很好，适合散步，也适合看书。", category="信息", source="能源")
        self.put("walk", body="独处的时候适合散步，也适合看书和写信。")
        self.put("report", body="电网接入要排队两年，这是引用的话，很长的一句。", category="报告")
        self.put("theirs", body="别人说电网接入要排队两年，很长的一句。", session=self.owner)
        self.owner("share", id="theirs", rev=1, scope="member", members=[self.me])
        self.job("episode", self.me, summary="节目里说电网接入非常慢，机房只好等待。")
        found = self.member("review_find", question="新建机房为什么要等电网接入？")
        self.assertEqual([item["id"] for item in found["items"]], ["grid", "episode"])
        first = found["items"][0]
        self.assertEqual([(part["section"], part["paragraph"]) for part in first["paragraphs"]], [("body", 1)])
        self.assertEqual((first["source"], first["rev"]), ("能源", 1))
        self.assertEqual(found["items"][1]["paragraphs"][0]["section"], "summary")
        # What it finds can be asked about as it is.
        from packages.foundation import reading
        self.assertEqual(reading.paragraphs(self.member("reader", kind="doc", id="grid")["body"])[1], first["paragraphs"][0]["text"])
        self.assertEqual(self.member("review_find", question="量子计算")["items"], [])
        self.assertEqual(self.member("review_find", question="散步", scope="noted")["items"], [])
        self.patch("walk", tags=["生活"])
        self.assertEqual([item["id"] for item in self.member("review_find", question="散步", tag="生活")["items"]], ["walk"])
        self.move("walk", 100)
        self.assertEqual([item["id"] for item in self.member("review_find", question="散步", scope="recent")["items"]], ["grid"])
        for bad in (dict(question=""), dict(question="a", scope="x"), dict(question=1)):
            self.reject(400, "invalid_request", self.member, "review_find", **bad)

    def test_guests_have_nothing_to_look_back_on(self):
        guest = self.join("guest")
        for op in lookback.OPERATIONS:
            self.reject(403, "read_only", guest, op)
        self.reject(403, "read_only", guest, "shelf", tag="a")


class SearchTests(unittest.TestCase):
    def test_short_names_are_found_with_marks_and_chinese_beside_them(self):
        row = lambda key, body: dict(kind="doc", id=key, rev=1, title=key, category="", source="", updated=1, body=body, text="")
        rows = [row("chip", "Tesla ships a new AI chip next year."), row("said", "They said that it was available again."), row("net", "今年开始大规模建设5G网络的基站和机房。")]
        names = lambda question: [item["id"] for item in lookback.find(question, rows)["items"]]
        self.assertEqual(names("What is AI?"), ["chip"])
        self.assertEqual(names("AI怎么样？"), ["chip"])
        self.assertEqual(names("5G 的进展"), ["net"])

    def test_a_long_shelf_is_searched_in_time(self):
        body = "\n\n".join(f"第 {n} 段讲的是机房和电网的关系，写得很长。" * 4 for n in range(40))
        rows = [dict(kind="doc", id=str(n), rev=1, title=f"文章 {n}", category="", source="", updated=1, body=body, text="") for n in range(1500)]
        start = time.process_time()
        found = lookback.find("新建机房为什么要等两年？电网 grid", rows)
        self.assertLess(time.process_time() - start, 6)
        self.assertEqual(sum(len(item["paragraphs"]) for item in found["items"]), lookback.PICKED)
        self.assertLessEqual(sum(len(part["text"]) for item in found["items"] for part in item["paragraphs"]), lookback.QUOTED)


class TeamLookBackTests(LookBackCases, unittest.TestCase):
    mode = "team"


class CloudLookBackTests(LookBackCases, unittest.TestCase):
    mode = "cloud"


if __name__ == "__main__":
    unittest.main()
