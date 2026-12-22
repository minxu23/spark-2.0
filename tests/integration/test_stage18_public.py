"""Stage 18: following, publishing, withdrawing and the isolation of private content."""
import json
import secrets
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

from packages.foundation import public_sources, public_text, publications, subscription_fetch
from packages.foundation.workspace import Problem, Workspace

FEED = "https://example.com/feed"


def entries(*names, host="example.com", day=1):
    return [dict(title="标题 " + name, url=f"https://{host}/{name}", guid=name, summary="",
                 published=f"2026-01-{day+i:02d}T08:00:00+00:00") for i, name in enumerate(names)]


class Stage18(unittest.TestCase):
    def setUp(self):
        self.root = Path(self.enterContext(tempfile.TemporaryDirectory()))
        self.owner = secrets.token_urlsafe(32)
        self.space = Workspace(self.root / "db", "cloud", self.owner)
        self.alice, self.bob = self.join(), self.join()
        self.feeds = {FEED: entries("a", "b")}
        self.enterContext(patch.object(subscription_fetch, "discover", side_effect=lambda url: self.feeds[url]))
        self.now = 1_800_000_000
        self.enterContext(patch("time.time", side_effect=lambda: self.now))

    def join(self, role="member", space=None):
        space = space or self.space
        invitation = space.call("invite", self.owner, dict(role=role))["invitation"]
        return space.call("join", invitation, {})["token"]

    def call(self, op, token=None, **data):
        return self.space.call(op, token or self.alice, data)

    def reject(self, code, reason, op, token=None, **data):
        with self.assertRaises(Problem) as exc:
            self.call(op, token, **data)
        self.assertEqual((exc.exception.code, exc.exception.reason), (code, reason))

    def source(self, url=FEED, name="来源", kind="info"):
        key = self.call("public_source_save", self.owner, name=name, kind=kind, url=url, about="简介")["id"]
        while public_sources.tick(self.space, clock=lambda: self.now):
            pass
        return key

    def document(self, body, title="文章", token=None, key="doc", base=0):
        return self.call("put", token, id=key, base=base, title=title, body=body, request=secrets.token_hex(8))

    # Following

    def test_follow_is_private_and_repeatable(self):
        key = self.source()
        self.assertEqual(self.call("public_latest")["items"], [])
        for _ in range(2):
            self.assertEqual(self.call("public_follow", id=key, follow=True), dict(id=key, followed=True))
        self.assertEqual([row["title"] for row in self.call("public_latest")["items"]], ["标题 b", "标题 a"])
        for token in (self.bob, self.owner):
            self.assertFalse(self.call("public_sources", token)["sources"][0]["followed"])
            self.assertEqual(self.call("public_latest", token)["items"], [])
        self.assertNotIn("follow", json.dumps(self.call("audit", self.owner)))
        for _ in range(2):
            self.assertFalse(self.call("public_follow", id=key, follow=False)["followed"])
        self.assertEqual(self.call("public_latest")["items"], [])
        # A source can be inspected before following it.
        self.assertEqual(len(self.call("public_latest", source=key)["items"]), 2)
        self.reject(404, "source_not_found", "public_follow", id="missing", follow=True)
        self.reject(400, "invalid_request", "public_follow", id=key, follow=1)

    def test_collect_uses_private_inbox_and_survives_unfollow(self):
        key = self.source()
        self.call("public_follow", id=key, follow=True)
        item = self.call("public_latest")["items"][0]
        self.assertEqual((item["waiting"], item["document"], item["job"]), (False, "", ""))
        queued = self.call("public_collect", source=key, id=item["id"])["item"]
        self.assertEqual(self.call("public_collect", source=key, id=item["id"])["item"], queued)
        inbox = self.call("subscription_inbox")
        self.assertEqual([(row["id"], row["title"], row["published"]) for row in inbox["items"]],
                         [(queued, "标题 b", "2026-01-02T08:00:00+00:00")])
        self.assertTrue(self.call("public_latest")["items"][0]["waiting"])
        plan = self.call("subscription_plan", version=inbox["version"], selected=[queued], ignore=[],
                         restore=[], allowAudio=False)["plan"]
        self.call("subscription_confirm", plan=plan)
        with patch.object(subscription_fetch, "article", return_value="正文"):
            document = self.call("subscription_start", plan=plan)["documents"][0]
        self.assertEqual(self.call("public_latest")["items"][0]["document"], document)

        self.assertEqual(self.call("subscription_inbox", self.bob)["items"], [])
        other = self.call("public_latest", self.bob, source=key)["items"][0]
        self.assertEqual((other["waiting"], other["document"]), (False, ""))
        self.reject(404, "not_found", "read", self.bob, id=document)

        self.call("public_follow", id=key, follow=False)
        self.call("public_source_remove", self.owner, id=key, revision=1)
        self.assertIn("正文", self.call("read", id=document)["body"])
        self.reject(404, "source_not_found", "public_collect", source=key, id=item["id"])

    def test_latest_merges_duplicates_and_pages(self):
        first = self.source()
        other = "https://other.example/feed"
        names = [f"n{i:03d}" for i in range(public_sources.PAGE + 5)]
        # Several items share one date, so paging must not rely on the date alone.
        self.feeds[other] = [dict(row, published="2026-01-01T08:00:00+00:00") for row in entries(*names)] + entries("a")
        second = self.source(other, "另一来源")
        for key in (first, second):
            self.call("public_follow", id=key, follow=True)
        page, seen = self.call("public_latest"), []
        while True:
            seen += [row["url"] for row in page["items"]]
            if not page["next"]:
                break
            page = self.call("public_latest", after=page["next"])
        self.assertEqual(len(seen), len(set(seen)))
        self.assertEqual(len(seen), len(names) + 2)
        for after in ("[]", "x", '["a","b"]', "[1e999,\"\"]", "[true,\"\"]"):
            self.reject(400, "invalid_request", "public_latest", after=after)

    def test_scheduler_keeps_items_after_failure_and_ignores_removed(self):
        key = self.source()
        self.assertFalse(public_sources.tick(self.space, clock=lambda: self.now))
        self.now += public_sources.INTERVAL
        del self.feeds[FEED]
        with patch.object(subscription_fetch, "discover", side_effect=OSError):
            self.assertTrue(public_sources.tick(self.space, clock=lambda: self.now))
        row = self.call("public_sources")["sources"][0]
        self.assertEqual((row["error"], row["checked"]), ("check_failed", self.now - public_sources.INTERVAL))
        self.assertEqual(len(self.call("public_latest", source=key)["items"]), 2)

        self.feeds[FEED] = entries("late")
        self.call("public_source_check", self.owner, id=key)

        def removed(url):
            self.call("public_source_remove", self.owner, id=key, revision=1)
            return self.feeds[url]
        with patch.object(subscription_fetch, "discover", side_effect=removed):
            self.assertTrue(public_sources.tick(self.space, clock=lambda: self.now))
        with self.space.transaction() as c:
            self.assertEqual(c.execute("SELECT count(*) FROM feed_items").fetchone()[0], 2)
        self.assertFalse(public_sources.tick(self.space, clock=lambda: self.now))

    def test_removed_source_needs_a_new_follow(self):
        key = self.source()
        self.call("public_follow", id=key, follow=True)
        self.call("public_source_remove", self.owner, id=key, revision=1)
        self.assertEqual([(row["id"], row["active"]) for row in self.call("public_sources")["sources"]], [(key, False)])
        self.assertEqual(self.call("public_sources", self.bob)["sources"], [])
        again = self.source()
        self.assertNotEqual(again, key)
        self.assertFalse(next(row for row in self.call("public_sources")["sources"] if row["id"] == again)["followed"])
        self.call("public_follow", id=key, follow=False)
        self.assertEqual([row["id"] for row in self.call("public_sources")["sources"]], [again])

    # Suggestions

    def test_suggestions(self):
        request = dict(name="建议", kind="info", url=FEED, note="值得读", confirm=True)
        self.reject(400, "invalid_request", "public_suggest", **dict(request, confirm=False))
        self.reject(400, "invalid_request", "public_suggest", **dict(request, url="http://example.com/feed"))
        mine = self.call("public_suggest", **request)
        self.assertEqual(self.call("public_suggest", **request), mine)
        self.call("public_suggest", self.bob, **request)
        self.assertNotIn("review", self.call("public_sources"))
        self.assertEqual(len(self.call("public_sources")["suggestions"]), 1)
        review = self.call("public_sources", self.owner)["review"]
        self.assertEqual(len(review), 2)
        self.assertNotIn("member", review[0])
        for op, data in [("public_review", dict(id=mine["id"], accept=True)), ("public_source_check", dict(id="x")),
                         ("public_source_save", dict(name="a", kind="info", url=FEED, about="")),
                         ("public_source_remove", dict(id="x", revision=1))]:
            self.reject(403, "owner_only", op, **data)
        accepted = self.call("public_review", self.owner, id=mine["id"], accept=True)
        self.assertEqual(self.call("public_sources", self.owner)["review"], [])
        self.assertEqual(self.call("public_sources", self.bob)["suggestions"][0]["state"], "accepted")
        # Acceptance lists the source. It never follows it for anyone.
        self.assertFalse(self.call("public_sources")["sources"][0]["followed"])
        self.reject(409, "already_reviewed", "public_review", self.owner, id=mine["id"], accept=False)
        self.assertEqual(self.call("public_suggest", **request), dict(listed=accepted["source"]))

    def test_suggestion_limit(self):
        for i in range(public_sources.MAX_PENDING):
            self.call("public_suggest", name="n", kind="info", url=f"https://example.com/{i}", note="", confirm=True)
        self.reject(429, "suggestion_limit", "public_suggest", name="n", kind="info", url=FEED, note="", confirm=True)

    def test_directory_revisions(self):
        key = self.source()
        self.reject(409, "duplicate_source", "public_source_save", self.owner, name="x", kind="info", url=FEED, about="")
        self.assertEqual(self.call("public_source_save", self.owner, id=key, revision=1, name="新名", about="")["revision"], 2)
        self.reject(409, "revision_conflict", "public_source_save", self.owner, id=key, revision=1, name="旧", about="")
        self.reject(409, "revision_conflict", "public_source_remove", self.owner, id=key, revision=1)

    # Publishing

    def post(self, token=None, **change):
        return self.call("publication_publish", token, **dict(dict(
            request="r", kind="clip", title="标题", text="正文", nickname="昵称", confirm=True), **change))

    def test_prepare_and_publish_own_document(self):
        self.document("链接: https://example.com/a\n\n正文==重点==[^note-1]\n\n![图](attachments/a.png)\n\n"
                      "[^note-1]: 私人批注\n\n## 读后感\n\n私人感想\n")
        draft = self.call("publication_prepare", id="doc")
        self.assertEqual(draft, dict(title="文章", text="正文重点", url="https://example.com/a",
                                     notes=3, images=1, localPaths=False, rev=1))
        self.reject(404, "not_found", "publication_prepare", self.bob, id="doc")
        source = dict(id="doc", rev=1)
        self.reject(404, "not_found", "publication_publish", self.bob, request="r", kind="clip", title="t",
                    text="x", nickname="n", confirm=True, source=source)
        self.document("改过", base=1)
        with self.assertRaises(Problem) as exc:
            self.post(source=source)
        self.assertEqual(exc.exception.reason, "revision_conflict")
        self.assertEqual(self.call("publication_list")["items"], [])
        post = self.post(source=dict(id="doc", rev=2), url=draft["url"])
        self.assertEqual(post["url"], draft["url"])
        self.assertNotIn("source", post)
        # A lost receipt can be confirmed again after the document changes. The snapshot stays the same.
        self.document("又改", base=2)
        self.assertEqual(self.post(source=dict(id="doc", rev=2), url=draft["url"]), post)
        self.reject(404, "not_found", "read", self.bob, id="doc")
        self.call("archive", id="doc", rev=3)
        self.reject(404, "not_found", "publication_prepare", id="doc")
        self.assertEqual(self.call("publication_list", self.bob)["items"], [post])
        self.call("publication_withdraw", id=post["id"], confirm=True)
        self.assertEqual(self.call("publication_list", self.bob)["items"], [])
        self.reject(400, "invalid_request", "publication_publish", request="2", kind="clip", title="t", text="x",
                    nickname="n", confirm=True, url="javascript:alert(1)")

    def test_shared_document_belongs_to_its_author(self):
        self.document("正文")
        member = self.call("capabilities", self.bob)["member"]
        self.call("share", id="doc", rev=1, scope="member", member=member)
        self.assertEqual(self.call("read", self.bob, id="doc")["body"], "正文")
        self.reject(404, "not_found", "publication_prepare", self.bob, id="doc")

    def test_administrator_hides_and_restores(self):
        post = self.post()
        self.assertNotIn("hidden", post)
        args = dict(id=post["id"], confirm=True)
        self.reject(403, "owner_only", "publication_hide", hidden=True, **args)
        self.reject(403, "owner_only", "publication_list", hidden=True)
        self.call("publication_hide", self.owner, hidden=True, **args)
        self.assertEqual(self.call("publication_list")["items"], [])
        self.assertEqual(self.call("publication_history")["items"], [dict(post, hidden=1)])
        self.assertEqual(self.post(), dict(post, hidden=1))
        self.assertEqual(self.call("publication_list")["items"], [])
        self.assertEqual(self.call("publication_list", self.owner, hidden=True)["items"], [dict(post, hidden=1)])
        self.call("publication_hide", self.owner, hidden=False, **args)
        self.assertEqual(self.call("publication_list")["items"], [post])
        # Restoring never overrides the author's own withdrawal.
        self.call("publication_withdraw", **args)
        self.call("publication_hide", self.owner, hidden=False, **args)
        self.assertEqual(self.call("publication_list")["items"], [])

    def test_private_notes_are_removed_or_refused(self):
        text = lambda body: public_text.prepare("题", body)["text"]
        self.assertEqual(text("---\ntitle: 私人\nurl: https://a.example/x\n---\n正文"), "正文")
        self.assertEqual(text("甲<!-- 私\n人 -->乙 %%私人%%丙"), "甲乙 丙")
        self.assertEqual(text("甲[^note-a]\n\n[^note-a]: 一\n    续\n\n    再续\n\n乙"), "甲\n\n乙")
        self.assertEqual(text("甲\n\n## 读后感\n私人\n### 小节\n私人\n## 公开章节\n乙"), "甲\n\n## 公开章节\n乙")
        self.assertEqual(text("见 [[私库/路径|文章]] 和 [附件](a/b.pdf)，[原文](https://a.example)"),
                         "见 文章 和 附件，[原文](https://a.example)")
        self.assertEqual(text("![[a.png]]甲![x](<a b.png>)![y](p(1).png)<img src=x>"), "甲")
        self.assertEqual(text("```\na ==b== <!-- c -->\n```"), "```\na ==b== <!-- c -->\n```")
        for body in ("---\ntitle: 私人\n正文", "甲 <!-- 未闭合", "甲\n### 读后感\n私人", "甲 %% 未闭合"):
            with self.assertRaises(Problem) as exc:
                text(body)
            self.assertEqual(exc.exception.reason, "private_notes_unresolved")
        self.assertTrue(public_text.prepare("题", "见 /Users/me/a.md")["localPaths"])
        for body, reason in (("==\n==\n![](a)"[6:], "nothing_to_publish"), ("字" * 50001, "text_too_long")):
            with self.assertRaises(Problem) as exc:
                text(body)
            self.assertEqual(exc.exception.reason, reason)

    # Permissions

    def test_only_active_cloud_members_with_a_primary_session(self):
        pair = self.call("pair")["pairing"]
        device = self.call("redeem", pair, label="phone")["token"]
        team = Workspace(self.root / "team", "team", self.owner)
        cases = [(self.space, device), (self.space, self.join("guest")), (team, self.owner)]
        for space, token in cases:
            info = space.call("capabilities", token, {})
            self.assertFalse(info["publicSources"] or info["publicManage"])
            for op in public_sources.OPERATIONS | publications.OPERATIONS:
                with self.assertRaises(Problem) as exc:
                    space.call(op, token, {})
                self.assertEqual(exc.exception.code, 403, op)
        self.assertFalse(public_sources.tick(team))
        self.assertEqual([self.call("capabilities", token)["publicManage"] for token in (self.alice, self.owner)],
                         [False, True])

    def test_existing_database_gains_columns(self):
        post = self.post()
        with self.space.transaction() as c:
            c.execute("ALTER TABLE publications DROP COLUMN url")
            c.execute("ALTER TABLE publications DROP COLUMN hidden")
        self.space = Workspace(self.root / "db", "cloud")
        self.assertEqual(self.call("publication_list")["items"], [post])


if __name__ == "__main__":
    unittest.main()
