"""Stage 18: following, publishing, withdrawing and the isolation of private content."""
import base64
import hashlib
import json
import secrets
import sqlite3
import struct
import tempfile
import unittest
import zlib
from contextlib import closing
from pathlib import Path
from unittest.mock import patch

from packages.foundation import public_pictures, public_sources, public_text, publications, subscription_fetch
from packages.foundation.workspace import Problem, Workspace

FEED = "https://example.com/feed"


def entries(*names, host="example.com", day=1):
    return [dict(title="标题 " + name, url=f"https://{host}/{name}", guid=name, summary="",
                 published=f"2026-01-{day+i:02d}T08:00:00+00:00") for i, name in enumerate(names)]


def jpeg(turned=1):
    def part(marker, body):
        return bytes((0xff, marker)) + struct.pack(">H", len(body) + 2) + body
    exif = b"Exif\0\0II*\0\x08\0\0\0" + struct.pack("<HHHII", 1, 0x112, 3, 1, turned) + b"\0\0\0\0GPS"
    return (b"\xff\xd8" + part(0xe0, b"JFIF\0" + b"\0"*9) + part(0xe1, exif) + part(0xe1, b"xmp") + part(0xfe, b"comment")
            + part(0xdb, b"\0"*65) + part(0xda, b"\0"*10) + b"\x12\xff\x00\x34\xff\xd0\x56" + b"\xff\xd9trailing")


def tiff(turned):
    return b"MM\0*\0\0\0\x08\0\x01\x01\x12\0\x03\0\0\0\x01" + struct.pack(">HHI", turned, 0, 0)


def png(text=True, exif=b"secret"):
    def part(name, body):
        return struct.pack(">I", len(body)) + name + body + struct.pack(">I", zlib.crc32(name + body))
    return (b"\x89PNG\r\n\x1a\n" + part(b"IHDR", struct.pack(">IIBBBBB", 1, 1, 8, 0, 0, 0, 0))
            + (part(b"tEXt", b"Comment\0secret") + part(b"eXIf", exif) if text else b"")
            + part(b"IDAT", zlib.compress(b"\0\0")) + part(b"IEND", b""))


class AddressSigns(unittest.TestCase):
    def test_a_comparison_in_code_is_no_highlight(self):
        body = "if (a == NULL) return; if (b == NULL) break; ==划线==和==a=b=="
        made = public_text.prepare("t", body)
        self.assertEqual((made["text"], made["notes"]), ("if (a == NULL) return; if (b == NULL) break; 划线和a=b", 2))

    def test_the_signs_of_a_wechat_address_are_no_highlight(self):
        body = "[一](https://mp.weixin.qq.com/s?__biz=MzA==&mid=1)不过[二](https://mp.weixin.qq.com/s?__biz=MzA==&mid=2)"
        made = public_text.prepare("t", body)
        self.assertEqual((made["text"], made["notes"]), (body, 0))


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
        with patch.object(subscription_fetch, "article", return_value=("", "正文")):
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

    def test_unexpected_error_does_not_hold_up_other_sources(self):
        other = "https://example.com/other"
        self.feeds[other] = entries("c")
        first, second = self.source(), self.source(other, "另一个")
        for broken in ("discover", "rows"):
            with self.subTest(broken):
                self.now += public_sources.INTERVAL
                with self.space.transaction() as c:
                    c.execute("UPDATE public_sources SET due=? WHERE id=?", (self.now - 1, first))
                    c.execute("UPDATE public_sources SET due=? WHERE id=?", (self.now, second))

                def discover(url):
                    if url != FEED:
                        return entries("fresh-" + broken)
                    if broken == "discover":
                        raise RuntimeError
                    return [*entries("half"), dict(entries("bad")[0], title=None)]
                with patch.object(subscription_fetch, "discover", side_effect=discover):
                    while public_sources.tick(self.space, clock=lambda: self.now):
                        pass
                rows = {row["id"]: row for row in self.call("public_sources")["sources"]}
                self.assertEqual((bool(rows[first]["error"]), rows[second]["error"]), (True, ""))
                self.assertIn("标题 fresh-" + broken,
                              [row["title"] for row in self.call("public_latest", source=second)["items"]])
                # A check that failed half way leaves nothing behind.
                self.assertEqual({row["title"] for row in self.call("public_latest", source=first)["items"]},
                                 {"标题 a", "标题 b"})

    def move(self, *names):
        """The publisher gives the article "a" a new address, but keeps its number."""
        for name in names:
            self.feeds[FEED] = [dict(entries("a")[0], url="https://example.com/" + name), entries("a", "b")[1]]
            self.now += public_sources.INTERVAL
            while public_sources.tick(self.space, clock=lambda: self.now):
                pass

    def test_article_keeps_its_state_after_its_address_changes(self):
        key = self.source()
        self.move("moved")
        def item(token=None):
            return next(row for row in self.call("public_latest", token, source=key)["items"] if row["title"] == "标题 a")
        self.assertFalse(item()["waiting"])
        self.call("public_collect", source=key, id=item()["id"])
        self.assertTrue(item()["waiting"])
        self.article(url="https://example.com/moved")
        self.assertEqual(item()["document"], "doc")
        self.article(self.bob, "bob")
        self.move("again")
        # Copies from the first, second and current address are all the same article.
        self.assertEqual((item()["document"], item(self.bob)["document"]), ("doc", "bob"))
        self.article(self.owner, "own", url="https://example.com/again")
        self.assertEqual(item(self.owner)["document"], "own")
        self.assertNotIn("bob", json.dumps(self.call("public_latest", source=key)))

    def test_highlights_meet_after_the_address_changes(self):
        self.source()
        mine = self.article()
        self.call("public_count", count=True, **mine)
        self.highlight(mine, 1)
        self.move("moved")
        theirs = self.article(self.bob, "bob", url="https://example.com/moved")
        self.assertEqual(self.counts(theirs, self.bob), {1: 1})
        self.call("public_count", self.bob, count=True, **theirs)
        self.highlight(theirs, 1, token=self.bob)
        self.assertEqual(self.counts(mine), {1: 2})
        source = self.call("public_sources", self.owner)["sources"][0]
        self.call("public_source_remove", self.owner, id=source["id"], revision=source["revision"])
        self.assertFalse(self.call("public_marks", self.bob, **theirs)["listed"])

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

    def test_sources_that_cannot_be_read(self):
        dead = dict(name="n", kind="info", url="https://skyfall.dev/rss.xml")
        self.reject(409, "source_unreadable", "public_source_save", self.owner, about="", **dead)
        self.reject(409, "source_unreadable", "public_suggest", note="", confirm=True, **dead)
        self.call("public_source_save", self.owner, name="n", kind="info", url="https://www.fastcompany.com/rss", about="")
        self.assertTrue(self.call("public_sources")["sources"][0]["limited"])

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
                                     notes=3, images=1, localPaths=False, rev=1, pictures=[], heic=0))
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
        self.assertEqual(self.call("publication_list", self.owner, hidden=True)["items"],
                         [dict(post, hidden=1, author=self.call("capabilities")["member"])])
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
        for heading in (" ## 读后感", "   ##  读后感  ", "## 读后感：", "## 读后感:", "## 读后感 ##", "##\t读后感", "## 以前的划线", "## 以前的划线："):
            with self.subTest(heading):
                draft = public_text.prepare("题", f"甲\n\n{heading}\n- 私人\n\n### 小节\n私人\n\n## 公开\n乙")
                self.assertEqual((draft["text"], draft["notes"]), ("甲\n\n## 公开\n乙", 1))
        self.assertEqual(text("- 划线\n  - 备注：私人\n    续\n\n\n    再续\n- 乙\n* 备注: 私人"), "- 划线\n- 乙")
        self.assertEqual(text("  [^note-a]: 一\n\n\n    续\n甲"), "甲")
        self.assertEqual(text("```\n## 读后感\n- 备注：示例\n```\n甲"), "```\n## 读后感\n- 备注：示例\n```\n甲")
        self.assertEqual(text("《活着》的读后感\n\n## 关于读后感\n甲"), "《活着》的读后感\n\n## 关于读后感\n甲")
        draft = public_text.prepare("题", "甲![图][p]![p]，[附件 [1]](a/b.pdf)、[稿子][D]、[原文][o]、[注][x]![图 [1]](a/c.png)\n\n"
                                    "[p]: attachments/p.png\n[d]: <a b/私人.pdf> \"稿\"\n[o]: https://a.example/o")
        self.assertEqual((draft["text"], draft["images"]), ("甲，附件 [1]、稿子、[原文][o]、[注][x]\n\n[o]: https://a.example/o", 3))
        for body in ("---\ntitle: 私人\n正文", "甲 <!-- 未闭合", "甲\n### 读后感\n私人", "甲 %% 未闭合", "甲\n\n读后感\n===\n私人",
                     "甲\n\n以前的划线：\n---\n私人", "甲\n## **读后感**\n私人", "甲\n> ## 读后感\n> 私人", "甲\n## 读后感（私人）\n私人"):
            with self.assertRaises(Problem) as exc:
                text(body)
            self.assertEqual(exc.exception.reason, "private_notes_unresolved")
        self.assertTrue(public_text.prepare("题", "见 /Users/me/a.md")["localPaths"])
        for body, reason in (("==\n==\n![](a)"[6:], "nothing_to_publish"), ("字" * (public_text.LIMIT + 1), "text_too_long")):
            with self.assertRaises(Problem) as exc:
                text(body)
            self.assertEqual(exc.exception.reason, reason)

    def test_long_article_can_be_published_whole(self):
        body = "字" * 120_000
        self.call("put", id="long", base=0, title="长文", body=body, request=secrets.token_hex(8))
        copy = self.call("publication_prepare", id="long")
        self.assertEqual(copy["text"], body)
        post = self.post(request="long", kind="clip", title="长文", text=body, source=dict(id="long", rev=copy["rev"]))
        self.assertEqual(post["text"], body)

    # Permissions

    def test_the_page_of_an_article_becomes_its_address(self):
        def copy(body):
            draft = public_text.prepare("题", body)
            return draft["url"], draft["text"]
        page = "https://a.example/x?p=1"
        self.assertEqual(copy(f"原网页：{page}\n\n正文"), (page, "正文"))
        self.assertEqual(copy(f"作者：甲\n\n> 引言\n\n原网页：{page}\n\n正文"), (page, "作者：甲\n\n> 引言\n\n正文"))
        # An address that lets everybody in who has it stays private.
        self.assertEqual(copy("原网页：https://a.example/x?token=1\n\n正文"), ("", "正文"))
        for body in ("见 原网页：https://a.example/x", "原网页：https://a.example/x\n\n原网页：https://b.example/y"):
            self.assertEqual(copy(body), ("", body))

    # Pictures

    def attach(self, files, base=0, token=None, key="doc"):
        attachments = [dict(name=name, data=base64.b64encode(raw).decode(), sha256=hashlib.sha256(raw).hexdigest())
                       for name, raw in files.items()]
        body = "\n\n".join(["正文", *(f"![图](attachments/{name})" for name in files)])
        return self.call("put", token, id=key, base=base, title="文章", body=body, request=secrets.token_hex(8),
                         attachments=attachments)

    def test_pictures_keep_their_place_when_asked(self):
        body = ("甲\n\n![一](attachments/b%20b.png)\n\n乙 ![[a.png|二]] 丙\n\n![三][r] <img alt=x src='x/c.png'>\n\n![一](<b b.png> \"题\")\n\n"
                "[![内](d.png)](https://a.example) ![缺](none.png) ［图片 9］ `![码](a.png)`\n\n[r]: a.png\n\n## 读后感\n![私](e.png)")
        names = ["a.png", "b b.png", "c.png", "d.png", "e.png"]
        copy = public_text.prepare("题", body, names)
        self.assertEqual(copy["order"], [1, 0, 2, 3])
        self.assertEqual(copy["text"], "甲\n\n［图片 1］\n\n乙 ［图片 2］ 丙\n\n［图片 2］ ［图片 3］\n\n［图片 1］\n\n"
                         "[［图片 4］](https://a.example)  〔图片 9〕 `![码](a.png)`")
        self.assertNotIn("［图片 1］", public_text.prepare("题", body)["text"])
        self.attach({"z.png": png(), "b.png": png(), "a.png": png()})
        placed = self.call("publication_prepare", id="doc", placed=True)
        self.assertEqual([row["name"] for row in placed["pictures"]], ["z.png", "b.png", "a.png"])
        self.assertEqual(placed["text"], "正文\n\n［图片 1］\n\n［图片 2］\n\n［图片 3］")
        self.assertNotIn("［图片", self.call("publication_prepare", id="doc")["text"])
        self.reject(400, "invalid_request", "publication_prepare", id="doc", placed=1)

    def test_question_mark_in_a_picture_name_keeps_its_place(self):
        for written in ("![图](<attachments/what%3F.png>)", "![[what?.png]]", "![图](<attachments/what?.png>)"):
            with self.subTest(written):
                self.assertEqual(public_text.prepare("题", "甲\n\n" + written, ["a.png", "what?.png"])["order"], [1])
        self.assertEqual(public_text.prepare("题", "甲 ![图](<a.png?b.png>)", ["a.png", "a.png?b.png"])["order"], [1])
        self.assertEqual(public_text.prepare("题", "甲 ![图](a.png?x=1)", ["a.png", "what?.png"])["order"], [0])
        self.assertEqual(public_text.prepare("题", "甲 ![图](none.png?u=/a.png)", ["a.png"])["order"], [])

    def test_chosen_pictures_are_published_without_metadata(self):
        photo = jpeg(turned=6)
        self.attach({"家门口.jpg": photo, "b.png": png(), "c.pdf": b"%PDF-1.4 private"})
        listed = self.call("publication_prepare", id="doc")["pictures"]
        self.assertEqual({row["name"]: row["type"] for row in listed},
                         {"b.png": "image/png", "家门口.jpg": "image/jpeg"})
        source = dict(id="doc", rev=1)
        plain = self.post(request="plain", source=source)
        self.assertNotIn("pictures", plain)
        post = self.post(source=source, pictures=["家门口.jpg"])
        self.assertEqual(post["pictures"], 1)
        self.assertNotIn("家门口", json.dumps(self.call("publication_list", self.bob), ensure_ascii=False))
        shown = self.call("publication_picture", self.bob, id=post["id"], position=0)
        preview = self.call("publication_picture", document="doc", rev=1, name="家门口.jpg")
        self.assertEqual(shown, preview)
        raw = base64.b64decode(shown["data"])
        for secret in (b"GPS", b"xmp", b"comment", b"trailing"):
            self.assertIn(secret, photo)
            self.assertNotIn(secret, raw)
        self.assertEqual(public_pictures.orientation(raw[12:]), 6)
        self.assertIn(b"\x12\xff\x00\x34\xff\xd0\x56", raw)
        self.reject(404, "picture_not_found", "publication_picture", self.bob, id=post["id"], position=1)
        self.reject(404, "not_found", "publication_picture", self.bob, document="doc", rev=1, name="b.png")
        # A retry must name the same pictures, and still works after the document changes.
        self.document("改过", base=1)
        self.assertEqual(self.post(source=source, pictures=["家门口.jpg"]), post)
        self.reject(409, "request_conflict", "publication_publish", request="r", kind="clip", title="标题",
                    text="正文", nickname="昵称", confirm=True, source=source, pictures=["b.png"])
        self.call("publication_hide", self.owner, id=post["id"], hidden=True, confirm=True)
        self.reject(404, "picture_not_found", "publication_picture", self.bob, id=post["id"], position=0)
        self.call("publication_picture", self.owner, id=post["id"], position=0)
        self.call("publication_hide", self.owner, id=post["id"], hidden=False, confirm=True)
        self.call("publication_withdraw", id=post["id"], confirm=True)
        for token in (self.bob, self.owner):
            self.reject(404, "picture_not_found", "publication_picture", token, id=post["id"], position=0)
        self.assertEqual(self.call("publication_picture", id=post["id"], position=0), shown)

    def test_heic_attachments_are_counted(self):
        heic = lambda brand: b"\0\0\0\x24ftyp" + brand + b"\0\0\0\0mif1heic"
        cases = [("无引用", "正文", {"a.heic": heic(b"heic")}, 1, 0),
                 ("混合", "正文\n\n![](a.heic)", {"a.heic": heic(b"heix"), "b.jpg": b"\xff\xd8\xff\xe0"}, 1, 1),
                 ("只有远程图片", "正文\n\n![](https://example.com/a.jpg)", {}, 0, 0),
                 ("其他文件", "正文", {"a.pdf": b"%PDF-1.7", "b.mp4": b"\0\0\0\x20ftypisom", "c.txt": b"x"}, 0, 0)]
        for index, (name, body, files, expected, offered) in enumerate(cases):
            with self.subTest(name):
                self.call("put", id=f"h{index}", base=0, title="图", body=body, request=f"h{index}", attachments=[
                    dict(name=key, data=base64.b64encode(raw).decode(), sha256=hashlib.sha256(raw).hexdigest())
                    for key, raw in files.items()])
                draft = self.call("publication_prepare", id=f"h{index}")
                self.assertEqual((draft["heic"], len(draft["pictures"])), (expected, offered))

    def test_picture_requests_are_checked(self):
        self.attach({"a.png": png(), "c.pdf": b"%PDF-1.4", "broken.jpg": jpeg()[:40]})
        source, base = dict(id="doc", rev=1), dict(kind="clip", title="t", text="x", nickname="n", confirm=True)
        for names, code, reason in ((["missing.png"], 404, "picture_not_found"),
                                    (["c.pdf"], 415, "unsupported_picture"),
                                    (["broken.jpg"], 415, "unsupported_picture"),
                                    (["a.png", "a.png"], 400, "invalid_request"),
                                    ("a.png", 400, "invalid_request"),
                                    ([str(n) for n in range(public_pictures.LIMIT + 1)], 400, "invalid_request")):
            with self.subTest(names=names):
                self.reject(code, reason, "publication_publish", request="q", source=source, pictures=names, **base)
        self.reject(400, "invalid_request", "publication_publish", request="q", pictures=["a.png"], **base)
        self.assertEqual(self.call("publication_history")["items"], [])

    def test_picture_formats(self):
        cleaned = public_pictures.clean(png())[1]
        self.assertNotIn(b"secret", cleaned)
        self.assertEqual(cleaned, png(text=False))
        # A sideways photo stays sideways, and nothing else from the block survives.
        turned = public_pictures.clean(png(exif=tiff(6) + b"secret"))[1]
        chunk = turned[turned.index(b"eXIf")-4:turned.index(b"IDAT")-4]
        self.assertEqual(chunk[8:-4], tiff(6))
        self.assertEqual(chunk[-4:], struct.pack(">I", zlib.crc32(b"eXIf" + tiff(6))))
        self.assertEqual(turned.replace(chunk, b""), png(text=False))
        self.assertEqual(public_pictures.clean(turned)[1], turned)
        self.assertEqual(public_pictures.clean(png(exif=tiff(1)))[1], png(text=False))
        def riff(*chunks):
            body = b"WEBP" + b"".join(struct.pack("<4sI", name, len(raw)) + raw + b"\0" * (len(raw) % 2)
                                      for name, raw in chunks)
            return b"RIFF" + struct.pack("<I", len(body)) + body
        source = riff((b"VP8X", b"\x1c" + b"\0"*9), (b"VP8L", b"abc"), (b"EXIF", b"secret"), (b"XMP ", b"secret"))
        self.assertEqual(public_pictures.clean(source + b"secret"),
                         ("image/webp", riff((b"VP8X", b"\x10" + b"\0"*9), (b"VP8L", b"abc"))))
        shape = b"\0"*9
        for prefix in (b"", b"Exif\0\0"):
            sideways = riff((b"VP8X", b"\x1c" + shape), (b"VP8L", b"abc"), (b"EXIF", prefix + tiff(8) + b"secret"), (b"XMP ", b"secret"))
            kept = riff((b"VP8X", b"\x18" + shape), (b"VP8L", b"abc"), (b"EXIF", tiff(8)))
            self.assertEqual(public_pictures.clean(sideways)[1], kept)
            self.assertEqual(public_pictures.clean(kept)[1], kept)
        frame = lambda *chunks: b"\1" * 16 + riff(*chunks)[12:]
        moving = lambda *extra: riff((b"VP8X", b"\x02" + b"\0"*9), (b"ANIM", b"\0"*6), (b"ANMF", frame((b"ALPH", b"a"), (b"VP8 ", b"abc"), *extra)))
        self.assertEqual(public_pictures.clean(moving((b"EXIF", b"secret"), (b"XMP ", b"secret!"), (b"note", b"secret")))[1], moving())
        cut = riff((b"ANMF", b"\1" * 16 + struct.pack("<4sI", b"VP8 ", 99) + b"abc"))
        nested = b"abc"
        for _ in range(3000):
            nested = b"\1" * 16 + struct.pack("<4sI", b"ANMF", len(nested)) + nested
        for raw in (cut, riff((b"ANMF", nested)), riff((b"ANMF", b"\1" * 16)), b"", b"GIF89a", b"<svg/>", png()[:-6], b"\xff\xd8\xff", jpeg()[:-20], source[:-4]):
            with self.subTest(raw=raw[:8]), self.assertRaises(Problem):
                public_pictures.clean(raw)

    # Notes beside the article and anonymous counts

    def article(self, token=None, key="doc", body="第一段\n\n第二段\n\n第三段", url="https://example.com/a"):
        self.document(f"链接: {url}\n\n{body}", token=token, key=key)
        return dict(kind="doc", id=key)

    def highlight(self, where, *indexes, token=None):
        now = self.call("reader", token, **where)
        self.call("reading_save", token, rev=now["rev"], version=now["version"], section="body", paragraph=0,
                  marks=[dict(section="body", paragraph=index, note="私人") for index in indexes], **where)

    def counts(self, where, token=None):
        return {row["paragraph"]: row["count"] for row in self.call("public_marks", token, **where)["counts"]}

    def test_counts_need_consent_and_follow_the_highlights(self):
        self.source()
        mine, theirs = self.article(), self.article(self.bob, "bob", body="第二段\n\n只有这里有")
        self.highlight(mine, 1, 2)
        self.assertEqual(self.call("public_marks", self.bob, **theirs),
                         dict(listed=True, counting=False, counts=[], notes=[]))
        self.assertTrue(self.call("public_count", count=True, **mine)["counting"])
        # The other copy only reports paragraphs that it has itself.
        self.assertEqual(self.counts(theirs, self.bob), {1: 1})
        self.call("public_count", self.bob, count=True, **theirs)
        self.highlight(theirs, 1, 2, token=self.bob)
        self.assertEqual(self.counts(mine), {1: 1, 2: 2})
        self.highlight(mine, 1)
        self.assertEqual(self.counts(theirs, self.bob), {1: 1, 2: 1})
        for table in ("public_counting", "public_highlights"):
            text = json.dumps([list(row) for row in self.rows(f"SELECT * FROM {table}")], ensure_ascii=False)
            self.assertNotIn("第", text)
            self.assertNotIn("私人", text)
        self.assertNotIn("public_count", json.dumps(self.call("audit", self.owner)))
        off = self.call("public_count", self.bob, count=False, **theirs)
        self.assertEqual((off["counting"], off["counts"]), (False, []))
        self.highlight(theirs, 1, token=self.bob)
        self.assertEqual(self.counts(mine), {1: 1})

    def test_exact_highlights_count_too(self):
        self.source()
        mine, theirs = self.article(), self.article(self.bob, "bob")
        phone = self.phone(self.alice)

        def patch(version, **change):
            return self.call("personal_patch", phone, target=mine, sourceRev=self.call("reader", **mine)["rev"],
                             baseVersion=version, request=str(version), **change)
        text = self.call("reader", **mine)["body"].split("\n\n")[1]
        mark = dict(section="body", paragraph=1, start=0, end=len(text), quote=text, note="私人")
        self.assertTrue(self.call("public_count", phone, count=True, **mine)["counting"])
        patch(0, set=dict(marksByID=dict(one=mark)))
        self.assertEqual(self.counts(theirs, self.bob), {1: 1})
        # A star says nothing about the marks, and a mark on the same paragraph counts once.
        patch(1, set=dict(starred=True))
        self.highlight(mine, 1)
        self.assertEqual(self.counts(theirs, self.bob), {1: 1})
        self.highlight(mine)
        patch(2, remove=["marksByID.one"])
        self.assertEqual(self.counts(theirs, self.bob), {})

    def rows(self, sql):
        with closing(sqlite3.connect(self.root/"db")) as c:
            return c.execute(sql).fetchall()

    def test_counts_leave_with_the_copy_or_the_member(self):
        self.source()
        mine, theirs = self.article(), self.article(self.bob, "bob")
        for where, token in ((mine, None), (theirs, self.bob)):
            self.call("public_count", token, count=True, **where)
            self.highlight(where, 1, token=token)
        self.assertEqual(self.counts(mine), {1: 2})
        self.call("archive", self.bob, id="bob", rev=1)
        self.assertEqual(self.counts(mine), {1: 1})
        self.call("restore", self.bob, id="bob", rev=2)
        self.assertEqual(self.counts(mine), {1: 2})
        # New text detaches the private highlights, so they no longer count either.
        self.document("链接: https://example.com/a\n\n第一段\n\n新文", base=3, token=self.bob, key="bob")
        self.assertEqual(self.counts(mine), {1: 1})
        # A second copy takes over instead of counting twice.
        copy = self.article(key="copy")
        self.highlight(copy, 1)
        self.call("public_count", count=True, **copy)
        self.assertEqual(self.counts(mine), {1: 1})
        self.assertFalse(self.call("public_marks", **mine)["counting"])
        member = self.call("capabilities")["member"]
        self.call("revoke", self.owner, id=member)
        fresh = self.article(self.bob, "fresh")
        self.assertEqual(self.counts(fresh, self.bob), {})

    def test_only_listed_articles_and_own_copies(self):
        key = self.source()
        private = self.article(key="private", url="https://example.com/not-listed")
        self.assertEqual(self.call("public_marks", **private), dict(listed=False, counting=False, counts=[], notes=[]))
        self.reject(409, "not_public", "public_count", count=True, **private)
        mine = self.article()
        self.call("share", id="doc", rev=1, scope="member",
                  member=self.call("capabilities", self.bob)["member"])
        self.assertEqual(self.call("reader", self.bob, **mine)["title"], "文章")
        self.reject(404, "not_found", "public_marks", self.bob, **mine)
        self.reject(404, "not_found", "public_count", self.bob, count=True, **mine)
        self.reject(400, "invalid_request", "public_count", count=1, **mine)
        self.call("public_count", count=True, **mine)
        self.highlight(mine, 1)
        source = self.call("public_sources", self.owner)["sources"][0]
        self.call("public_source_remove", self.owner, id=key, revision=source["revision"])
        self.assertEqual(self.call("public_marks", **mine), dict(listed=False, counting=True, counts=[], notes=[]))
        # Consent can always be withdrawn.
        self.assertFalse(self.call("public_count", count=False, **mine)["counting"])
        self.assertEqual(self.rows("SELECT * FROM public_highlights"), [])

    def test_public_note_beside_the_article(self):
        self.source()
        mine, theirs = self.article(body="第一段==重点==\n\n第二段"), self.article(self.bob, "bob", body="新增\n\n第一段重点")
        anchor = dict(mine, rev=1, paragraph=1)
        self.assertEqual(self.call("publication_prepare", anchor=anchor),
                         dict(title="文章", quote="第一段重点", url="https://example.com/a", listed=True))
        note = dict(request="n", kind="annotation", title="文章", text="我的看法", nickname="昵称", confirm=True)
        self.reject(409, "revision_conflict", "publication_publish", anchor=dict(anchor, rev=2), **note)
        self.reject(400, "invalid_request", "publication_publish", anchor=dict(anchor, paragraph=9), **note)
        self.reject(400, "invalid_request", "publication_publish", anchor=anchor, **dict(note, kind="clip"))
        self.reject(404, "not_found", "publication_publish", self.bob, anchor=anchor, **note)
        post = self.call("publication_publish", anchor=anchor, **note)
        self.assertEqual(self.call("publication_publish", anchor=anchor, **note), post)
        self.assertFalse({"item", "anchor", "picked", "author"} & post.keys())
        self.assertEqual(self.call("public_marks", self.bob, **theirs)["notes"], [dict(post, paragraph=2, mine=False)])
        self.assertEqual(self.call("public_marks", **mine)["notes"], [dict(post, paragraph=1, mine=True)])
        self.document("链接: https://example.com/a\n\n改写", base=1, token=self.bob, key="bob")
        self.assertIsNone(self.call("public_marks", self.bob, **theirs)["notes"][0]["paragraph"])
        self.call("publication_hide", self.owner, id=post["id"], hidden=True, confirm=True)
        self.assertEqual(self.call("public_marks", self.bob, **theirs)["notes"], [])
        self.call("publication_hide", self.owner, id=post["id"], hidden=False, confirm=True)
        self.call("publication_withdraw", id=post["id"], confirm=True)
        self.assertEqual(self.call("public_marks", self.bob, **theirs)["notes"], [])

    def test_only_active_cloud_members_with_a_primary_session(self):
        team = Workspace(self.root / "team", "team", self.owner)
        cases = [(self.space, self.join("guest")), (team, self.owner)]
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

    def phone(self, token):
        pair = self.call("pair", token)["pairing"]
        return self.call("redeem", pair, label="phone")["token"]

    def test_a_paired_phone_takes_part_without_managing(self):
        phone, boss = self.phone(self.alice), self.phone(self.owner)
        source = self.call("public_source_save", self.owner, name="公开来源", kind="info", url=FEED, about="")
        self.call("public_suggest", self.bob, name="建议", kind="info", url="https://example.com/other", note="", confirm=True)
        for token in (phone, boss):
            info = self.call("capabilities", token)
            self.assertTrue(info["publicSources"] and info["publicMarks"] and info["publicationHistory"]
                            and info["publicationPictures"] and info["publicationLayout"])
            self.assertFalse(info["publicManage"] or info["memberStorage"] or info["subscriptionSources"])
            self.assertNotIn("review", self.call("public_sources", token))
            for op in public_sources.MANAGE | {"publication_hide", "nickname_assign"}:
                self.reject(403, "owner_only", op, token)
        self.call("public_follow", phone, id=source["id"], follow=True)
        self.assertTrue(self.call("public_sources", self.alice)["sources"][0]["followed"])
        self.assertFalse(self.call("public_sources", boss)["sources"][0]["followed"])
        post = self.post(phone)
        self.assertEqual(self.call("publication_history", self.alice)["items"], [post])
        self.assertNotIn("author", self.call("publication_list", boss)["items"][0])
        self.assertIn("author", self.call("publication_list", self.owner)["items"][0])
        self.reject(403, "owner_only", "publication_list", boss, hidden=True)
        # A post that the owner took down stays hidden from the phone of the owner too.
        self.call("publication_hide", self.owner, id=post["id"], hidden=True, confirm=True)
        self.assertEqual(self.call("publication_list", boss)["items"], [])
        self.call("publication_withdraw", phone, id=post["id"], confirm=True)
        self.assertTrue(self.call("publication_history", self.alice)["items"][0]["withdrawn"])

    def test_a_phone_loses_the_square_with_its_pairing_and_guests_never_have_it(self):
        phone = self.phone(self.alice)
        self.assertEqual(self.call("publication_list", phone)["items"], [])
        self.call("unpair", id=self.call("devices")["items"][0]["id"])
        for op in ("public_sources", "publication_list", "public_marks"):
            self.reject(403, "access_denied", op, phone)
        self.reject(403, "read_only", "pair", self.join("guest"))

    def test_existing_database_gains_columns(self):
        post = self.post()
        with self.space.transaction() as c:
            c.execute("DROP INDEX stored_publications")
            c.execute("ALTER TABLE publications DROP COLUMN url")
            c.execute("ALTER TABLE publications DROP COLUMN hidden")
        self.space = Workspace(self.root / "db", "cloud")
        self.assertEqual(self.call("publication_list")["items"], [post])


if __name__ == "__main__":
    unittest.main()
