"""Short videos and recurring columns gathered in the lists, on isolated Team and Cloud workspaces."""
import json
import secrets
import tempfile
import unittest
from pathlib import Path

from packages.foundation import folding
from packages.foundation.workspace import Problem, Workspace
from servers.service import Session


class Recognized(unittest.TestCase):
    def found(self, *titles):
        return [prefix for prefix, _ in folding.columns(titles)]

    def test_numbered_dated_and_same_titles_make_a_column(self):
        self.assertEqual(self.found("Ghostty Devlog 001", "Ghostty Devlog 002", "Ghostty Devlog 003"), ["Ghostty Devlog"])
        self.assertEqual(self.found("周报第 12 期", "周报第 13 期", "周报第 14 期"), ["周报"])
        self.assertEqual(self.found("Links: a (1 Dec 2026)", "Links: b (2 Dec 2026)", "Links: c (3 Dec 2026)"), ["Links"])

    def test_a_subject_or_a_version_is_not_a_column(self):
        self.assertEqual(self.found("Claude 3 is out", "Claude 4 is out", "Claude 5 is out"), [])
        self.assertEqual(self.found("How we build A", "How we build B", "How we build C"), [])
        self.assertEqual(self.found("Ghostty Devlog 001", "Ghostty Devlog 002"), [])


class FoldingCases:
    def setUp(self):
        self.path = Path(self.enterContext(tempfile.TemporaryDirectory())) / "service.sqlite"
        self.token = secrets.token_urlsafe(32)
        self.space = Workspace(self.path, self.mode, owner=self.token, enabled=True)
        self.owner = Session(self.space, self.token)
        invitation = self.owner("invite", role="member")["invitation"]
        self.member = Session(self.space, self.space.call("join", invitation, {})["token"])
        self.count = 0

    def put(self, title, source, category="信息", link="https://example.invalid/a"):
        self.count += 1
        key = f"d{self.count}"
        self.member("put", request="r" + key, id=key, title=title, body=f"链接: {link}\n\n正文", base=0,
                    category=category, source=source)
        return key

    def fill(self):
        self.columns = [self.put(f"Devlog {n:03}", "甲") for n in (1, 2, 3)]
        self.plain = [self.put(title, "甲") for title in ("一篇长文", "另一篇", "第三篇", "第四篇")]
        self.short = self.put("片段", "节目", "播客", "https://www.youtube.com/shorts/aaaaaaaaaaa")
        self.episode = self.put("单集", "节目", "播客", "https://www.youtube.com/watch?v=bbbbbbbbbbb")

    def shelf(self, **more):
        return {item["id"]: item.get("fold") for item in self.member("shelf", folded=True, **more)["items"]}

    def prefer(self, value):
        saved = self.member("personal_get", target={"kind": "preferences"})
        self.count += 1
        self.member("personal_patch", target={"kind": "preferences"}, baseVersion=saved["version"],
                    set={"folding": value}, remove=[], request=f"p{self.count}")

    def test_lists_name_what_they_gather_only_when_asked(self):
        self.fill()
        found = self.shelf()
        self.assertEqual({found[key]["title"] for key in self.columns}, {"Devlog"})
        self.assertEqual(found[self.short], {"kind": "short"})
        self.assertIsNone(found[self.episode])
        self.assertFalse(any(found[key] for key in self.plain))
        self.assertFalse(any("fold" in item for item in self.member("shelf")["items"]))

    def test_unread_numbers_leave_the_gathered_out(self):
        self.fill()
        self.assertEqual(self.member("shelf_facets")["lists"]["unread"], 9)
        self.assertEqual(self.member("shelf_facets", folded=True)["lists"]["unread"], 5)

    def test_a_source_opens_by_its_sides(self):
        self.fill()
        self.assertEqual(set(self.shelf(source="甲", part="column:Devlog")), set(self.columns))
        self.assertEqual(set(self.shelf(source="甲", part="main")), set(self.plain))
        self.assertEqual(set(self.shelf(source="节目", part="short")), {self.short})
        found = self.member("folds", source="甲")
        self.assertEqual((found["main"], found["short"], [(c["title"], c["count"]) for c in found["columns"]]),
                         (4, 0, [("Devlog", 3)]))

    def test_the_member_has_the_last_word(self):
        self.fill()
        self.prefer({"off": [{"source": "甲", "title": "Devlog"}], "together": ["节目"],
                     "series": [{"source": "", "title": "长文", "name": "长文"}],
                     "items": {"doc:" + self.episode: "short", "doc:" + self.plain[1]: "plain"}})
        found = self.shelf()
        self.assertFalse(any(found[key] for key in self.columns))
        self.assertIsNone(found[self.short])
        self.assertEqual(found[self.episode], {"kind": "short"})
        self.assertEqual(found[self.plain[0]]["name"], "长文")

    def test_stopping_one_column_leaves_the_others(self):
        self.fill()
        self.prefer({"off": [{"source": "甲", "title": "ev"}]})
        self.assertTrue(all(self.shelf()[key] for key in self.columns))

    def test_a_job_is_short_by_its_length_or_its_address(self):
        import sqlite3
        self.count = 100
        jobs = {"long": ("cccccccccc1", 600), "brief": ("cccccccccc2", 120), "linked": ("cccccccccc3", 0)}
        me = self.member("capabilities")["member"]
        with sqlite3.connect(self.path) as db:
            for key, (video, seconds) in jobs.items():
                db.execute("INSERT INTO jobs(id,owner,state,created,payload,transcript,summary) VALUES(?,?,'done',1,?,'正文','')",
                           (key, me, json.dumps({"video": video})))
                db.execute("INSERT INTO job_media VALUES(?,?,'[]')", (key, seconds))
                db.execute("INSERT INTO material_labels VALUES('job',?,'播客','节目')", (key,))
            db.execute("INSERT INTO feed_items VALUES('s','yt:cccccccccc3','','t','https://www.youtube.com/shorts/cccccccccc3','','cccccccccc3','new')")
        found = self.shelf()
        self.assertEqual({key for key in jobs if found[key]}, {"brief", "linked"})

    def test_episode_length_on_the_shelf(self):
        import sqlite3
        from contextlib import closing
        me = self.member("capabilities")["member"]
        with closing(sqlite3.connect(self.path)) as db, db:
            for key, media, feed in (("measured", 179, 200), ("edge", 180, None), ("feed", 0, 156), ("unknown", 0, 0)):
                db.execute("INSERT INTO jobs(id,owner,state,created,payload,transcript,summary) VALUES(?,?,'done',1,'{}','正文','')",
                           (key, me))
                db.execute("INSERT INTO job_media VALUES(?,?,'[]')", (key, media))
                if feed is not None:
                    db.execute("INSERT INTO job_podcast VALUES(?,'','','',?,'')", (key, feed))
        rows = {item["id"]: item for item in self.member("shelf")["items"]}
        self.assertEqual({key: item.get("seconds") for key, item in rows.items()},
                         {"measured": 179, "edge": 180, "feed": 156, "unknown": None})

    def test_most_of_a_source_is_not_hidden(self):
        keys = [self.put(f"Devlog {n:03}", "乙") for n in (1, 2, 3, 4)]
        self.assertFalse(any(self.shelf()[key] for key in keys))

    def test_a_malformed_choice_is_refused(self):
        for value in ({"series": [{"source": "", "title": " ", "name": ""}]}, {"items": {"doc:a": "long"}}, {"other": []}):
            with self.assertRaises(Problem):
                self.prefer(value)


class TeamFolding(FoldingCases, unittest.TestCase):
    mode = "team"


class CloudFolding(FoldingCases, unittest.TestCase):
    mode = "cloud"


if __name__ == "__main__":
    unittest.main()
