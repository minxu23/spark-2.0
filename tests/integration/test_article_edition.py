"""Summary and translation of articles by the member's own model."""
import json
import time
import unittest
from unittest.mock import patch

from packages.episodes import articles as writer
from packages.episodes.captions import Failure
from packages.episodes.edition import JSON_ONLY
from packages.foundation import articles, reading, subscription_flow
from test_cloud_episodes import CHOICE, OWNER, Server, Worker, collected

LONG = "This is a longer sentence about the product that people use every day. "
BODY = f"""链接: https://x.example/a

# A heading in English

Dwarkesh Patel

First [link](https://x.example/b) paragraph. {LONG}

- one item of a list
  - a nested item of it
2. the third item text

> Somebody said this

```py
code = 1

print(code)
```

0:00

{LONG * 2}"""


def model(prompt, limit=0):
    part = prompt.split(JSON_ONLY, 1)[1]
    if '"tldr"' in prompt:
        return json.dumps(dict(tldr="一句结论", points=["要点一", "要点二"]), ensure_ascii=False)
    return json.dumps({key: "译文：" + text if len(text) > 15 else text for key, text in json.loads(part).items()}, ensure_ascii=False)


def written(task, note=None):
    return writer.write(task["body"], model, "m", "some/model")


def whole(body, ask=model, **more):
    return articles.compose(body, writer.write(body, ask, "m", "some/model", **more))[0]


class Writer(unittest.TestCase):
    def test_original_stays_and_translations_stand_below(self):
        result = whole(BODY)
        self.assertTrue(result.startswith("链接: https://x.example/a\n\n**一句结论**\n\n- 要点一\n- 要点二\n\n*由 some/model 根据原文整理，可能有误。*\n\n## 原文\n\n# A heading"))
        self.assertIn("# A heading in English\n\n> 译文：A heading in English\n\nDwarkesh Patel\n\nFirst", result)
        self.assertIn("2. the third item text\n\n> - 译文：one item of a list\n>   - 译文：a nested item of it\n> 2. 译文：the third item text\n\n> Somebody said this\n\n> 译文：Somebody", result)
        self.assertIn("```py\ncode = 1\n\nprint(code)\n```\n\n0:00\n\n", result)
        self.assertEqual(articles.unfit(result), "already_organized")

    def test_chinese_article_gets_a_summary_only(self):
        text = "这是一篇中文文章，讲 Spark 的用法。" * 20
        self.assertEqual(whole(text).split("## 原文\n\n")[1], text)

    def test_long_article_is_condensed_first(self):
        asked = []

        def ask(prompt, limit):
            asked.append(prompt)
            return '{"brief":"归纳"}' if "600 字" in prompt else model(prompt)
        writer.write("\n\n".join(["中文段落。" * 200] * 20), ask, "m", "w")
        self.assertGreater(sum("600 字" in prompt for prompt in asked), 1)
        self.assertIn("归纳", asked[-1])

    def test_answers_with_foreign_links_or_without_a_translation_are_refused(self):
        def ask(change):
            def answer(prompt, limit):
                if '"tldr"' in prompt:
                    return model(prompt)
                return json.dumps({key: change(text) for key, text in json.loads(prompt.split(JSON_ONLY, 1)[1]).items()}, ensure_ascii=False)
            return answer
        for change in (lambda text: "译文 https://evil.example/x", lambda text: "译文 ![](a)", lambda text: text):
            with self.assertRaises(Failure) as caught:
                writer.write((LONG * 2 + "\n\n") * 4, ask(change), "m", "w")
            self.assertEqual(caught.exception.reason, "model_answer")
        # One paragraph that the model never manages costs only its own translation.
        text = "\n\n".join([LONG + str(number) for number in range(8)])
        result = whole(text, ask(lambda part: "no" * 40 if part.endswith("3") else "译文：" + part))
        self.assertEqual(result.count("\n> 译文"), 7)

    def test_blank_lines_and_code_stay_as_they_are(self):
        body = "\n\n" + LONG + "\n\n\n```\na\n\n\nb\n```\n  \n" + LONG + "\n"
        result = whole(body)
        self.assertEqual(result.split("## 原文\n\n")[1].replace("\n\n> 译文：" + LONG.strip(), ""), body.strip("\n").replace(LONG, LONG) + "\n")

    def test_one_long_paragraph_goes_out_in_pieces(self):
        asked = []

        def ask(prompt, limit):
            asked.append(len(prompt))
            return '{"brief":"归纳"}' if "600 字" in prompt else model(prompt)
        result = whole((LONG.strip() + "\n") * 900, ask)
        self.assertLess(max(asked), 26000)
        self.assertEqual(result.count("\n> 译文"), 1)

    def test_names_addresses_and_other_scripts(self):
        reference = "Dwarkesh Patel, Sergey Levine and others. Journal of Robotics and Machine Learning 12"
        text = "\n\n".join([LONG + "(see https://x.example/a)"] * 3 + ["- " + reference] * 5)

        def ask(prompt, limit):
            if '"tldr"' in prompt:
                return model(prompt)
            return json.dumps({key: part if part == reference else "译文（见 https://x.example/a）、完" for key, part in
                               json.loads(prompt.split(JSON_ONLY, 1)[1]).items()}, ensure_ascii=False)
        self.assertEqual(whole(text, ask).count("\n> 译文"), 3)
        for foreign in ("Это длинное предложение о продукте.", "これは製品についての長い文章です。", "이것은 제품에 관한 긴 문장입니다."):
            self.assertIn("\n> 译文：", whole(foreign * 9))

    def test_saved_steps_are_not_paid_again(self):
        saved, asked = {}, []

        def ask(prompt, limit):
            asked.append(prompt)
            return model(prompt)
        first = writer.write(BODY, ask, "m", "w", saved=saved, keep=saved.__setitem__)
        count = len(asked)
        self.assertEqual((writer.write(BODY, ask, "m", "w", saved=saved), len(asked)), (first, count))


class Articles(Server):
    def setUp(self):
        super().setUp()
        self.choose(self.alice)

    def put(self, body=BODY, token=None, key="a", base=0):
        return self.call(token or self.alice, "put", id=key, title="T", body=body, base=base, request=f"{key}{base}")

    def organize(self, key="a", token=None):
        return self.call(token or self.alice, "article_organize", id=key, model="some/model")

    def step(self, answer=written):
        worker = Worker(article=answer)
        self.assertTrue(articles.step(self.space, worker))
        return worker

    def items(self):
        return [(item["id"], item["state"], item["error"]) for item in self.call(self.alice, "articles")["items"]]

    def body(self, key="a"):
        return self.call(self.alice, "read", id=key)["body"]

    def test_article_is_organized_with_its_marks(self):
        self.put()
        paragraph = next(index for index, part in enumerate(reading.paragraphs(BODY)) if part.startswith("First"))
        found = self.call(self.alice, "reader", kind="doc", id="a")
        self.call(self.alice, "reading_save", kind="doc", id="a", rev=found["rev"], version=found["version"], section="body",
                  paragraph=paragraph, marks=[dict(section="body", paragraph=paragraph, note="看这里")])
        self.assertEqual(self.organize()["state"], "queued")
        task = self.step().seen[0]
        self.assertEqual((task["stage"], task["model"]["key"], task["title"]), ("article", CHOICE["key"], "T"))
        self.assertEqual(self.items(), [("a", "done", "")])
        self.assertIn("## 原文", self.body())
        with self.space.transaction() as c:
            rows = c.execute("SELECT state FROM reading_state WHERE resource='a' AND content=?",
                             (reading.content_key(self.body(), ""),)).fetchall()
            self.assertEqual(c.execute("SELECT count(*) FROM earlier_marks").fetchone()[0], 0)
            self.assertEqual(c.execute("SELECT count(*) FROM article_steps").fetchone()[0], 0)
        self.assertEqual(len(rows), 1)
        mark, = json.loads(rows[0]["state"])["marks"]
        self.assertTrue(reading.paragraphs(self.body())[mark["paragraph"]].startswith("First"))
        self.refused("already_organized", self.alice, "article_organize", id="a", model="some/model")
        self.assertFalse(articles.step(self.space, Worker()))

    def test_only_the_model_that_was_shown_and_only_own_private_articles(self):
        self.put()
        self.refused("terms_changed", self.alice, "article_organize", id="a", model="other/model")
        self.choose(self.bob)
        self.refused("not_found", self.bob, "article_organize", id="a", model="some/model")
        self.refused("unknown_article", self.bob, "article_cancel", id="a")
        self.put("short", key="s")
        self.refused("article_short", self.alice, "article_organize", id="s", model="some/model")
        self.organize()
        self.assertEqual(self.call(self.bob, "articles")["items"], [])
        self.choose(self.alice, model="new/model")
        self.step()
        self.assertEqual(self.items(), [("a", "failed", "model_unavailable")])
        self.assertEqual(self.body(), BODY)

    def test_changes_meanwhile_are_never_overwritten(self):
        self.put()
        self.organize()

        def edited(task, note):
            self.put(BODY + "\n\nmine", base=1)
            return written(task)
        self.step(edited)
        self.assertEqual((self.items(), self.body()), ([("a", "failed", "article_changed")], BODY + "\n\nmine"))
        self.organize()

        def shared(task, note):
            with self.space.transaction() as c:
                c.execute("UPDATE docs SET team=1 WHERE id='a'")
            return written(task)
        self.step(shared)
        self.assertEqual(self.items()[0][2], "article_shared")
        self.refused("article_shared", self.alice, "article_organize", id="a", model="some/model")

    def test_worker_cannot_change_the_original(self):
        self.put()
        self.organize()
        self.step(lambda task, note: dict(written(task), below=[[4, "> 译\n\nLast words"]]))
        self.assertEqual((self.items(), self.body()), ([("a", "failed", "stage_failed")], BODY))

    def test_cancel_interruption_and_failure(self):
        self.put()
        self.organize()

        def interrupted(task, note):
            note(dict(step="k" * 64, value="v"))
            self.assertEqual(self.items(), [("a", "running", "")])
            self.call(self.alice, "article_cancel", id="a")
            return written(task)
        self.step(interrupted)
        self.assertEqual((self.items(), self.body()), ([], BODY))
        self.organize()
        self.assertEqual(self.step(lambda task, note: dict(error="model_credit")).seen[0]["steps"], {"k" * 64: "v"})
        self.assertEqual(self.items(), [("a", "failed", "model_credit")])
        self.organize()
        with self.space.transaction() as c:
            c.execute("UPDATE article_tasks SET state='running',run='x'")
        self.space.recover()
        self.assertEqual(self.items(), [("a", "queued", "")])

    def test_removed_member_and_closed_report(self):
        self.put()
        self.organize()

        def removed(task, note):
            with self.space.transaction() as c:
                c.execute("UPDATE members SET active=0 WHERE id=(SELECT owner FROM docs WHERE id='a')")
            return written(task)
        self.step(removed)
        with self.space.transaction() as c:
            self.assertEqual(c.execute("SELECT count(*) FROM article_tasks").fetchone()[0], 0)
            self.assertEqual(c.execute("SELECT body FROM docs WHERE id='a'").fetchone()[0], BODY)
            c.execute("UPDATE members SET active=1")
            c.execute("INSERT INTO report_access VALUES('a','gone')")
        self.refused("not_found", self.alice, "article_organize", id="a", model="some/model")

    def test_episodes_and_articles_take_turns(self):
        for key in "ab":
            self.put(key=key)
            self.organize(key)
        self.submit(self.alice)
        worker = Worker(collect=collected(), summarize=self.translated, article=written)
        self.space.step(worker, "collect")
        self.space.step(worker, "summarize")
        self.space.step(worker, "summarize")
        self.assertEqual(sorted(task["stage"] for task in worker.seen[1:]), ["article", "summarize"])

    def test_collected_articles_are_organized_when_the_plan_says_so(self):
        source = self.call(self.alice, "subscription_save", name="S", url="https://x.example/feed", kind="info", group="")
        rows = [dict(title=f"T{n}", url=f"https://x.example/{n}", published="", guid="", summary="") for n in range(3)]
        with (patch.object(subscription_flow.fetch, "discover", return_value=rows),
              patch.object(subscription_flow.fetch, "article", return_value=("T", LONG * 5))):
            snapshot = self.call(self.alice, "subscription_check", ids=[source["id"]] if "id" in source else [source["sources"][0]["id"]])
            keys = [item["id"] for item in snapshot["items"]]

            def collect(chosen, **more):
                plan = self.call(self.alice, "subscription_plan", version=snapshot["version"], selected=chosen, ignore=[], restore=[],
                                 allowAudio=False, **more)
                self.call(self.alice, "subscription_confirm", plan=plan["plan"])
                return plan, self.call(self.alice, "subscription_start", plan=plan["plan"])
            plan, done = collect(keys[:1])
            self.assertEqual((plan["model"], plan["organizing"], "organizing" in done, self.items()), ("仅抓取正文", 0, False, []))
            plan, done = collect(keys[1:2], organize=True)
            self.assertEqual((plan["model"], plan["paidModel"], plan["organizing"], done["organizing"]), ("some/model", True, 1, 1))
            self.assertEqual(self.items(), [(done["documents"][0], "queued", "")])
            self.call(self.alice, "model_remove")
            plan, done = collect(keys[2:], organize=True)
            self.assertEqual((plan["organizing"], "organizing" in done), (0, False))
        self.assertEqual(self.call(self.alice, "capabilities")["articleEdition"], True)
