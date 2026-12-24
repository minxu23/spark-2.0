import secrets
import tempfile
import unittest
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
from unittest.mock import patch

from packages.foundation import account, publications
from packages.foundation.workspace import Problem, Workspace


class Publications(unittest.TestCase):
    def setUp(self):
        self.root = Path(self.enterContext(tempfile.TemporaryDirectory()))
        self.owner = secrets.token_urlsafe(32)
        self.space = Workspace(self.root / "db", "cloud", self.owner)
        self.member = self.join(self.space, "member")
        self.clock = self.enterContext(patch("time.time", return_value=1000))
        self.payload = dict(request="private-key", kind="annotation", title="标题",
                            text="第一行\n第二行", nickname="昵称", confirm=True)

    def join(self, space, role):
        invitation = space.call("invite", self.owner, dict(role=role))["invitation"]
        return space.call("join", invitation, {})["token"]

    def call(self, action, token=None, **data):
        return self.space.call("publication_" + action, token or self.member, data)

    def reject(self, code, function, *args, **kwargs):
        with self.assertRaises(Problem) as exc:
            function(*args, **kwargs)
        self.assertEqual(exc.exception.code, code)

    def test_history_and_restart(self):
        for token in (self.owner, self.member):
            self.assertTrue(self.space.call("capabilities", token, {})["publicationHistory"])
        with ThreadPoolExecutor(4) as pool:
            results = list(pool.map(lambda _: self.call("publish", **self.payload), range(4)))
        item = results[0]
        self.assertEqual(results, [item] * 4)
        self.assertEqual((item["created"], item["withdrawn"]), (1000, 0))
        self.assertEqual(set(item), set("id kind title text nickname created withdrawn seq".split()))
        other = self.call("publish", self.owner, **dict(self.payload, kind="clip", nickname="所有者"))
        self.assertEqual([{key: value for key, value in row.items() if key != "author"} for row in self.call("list", self.owner)["items"]],
                         [other, item])
        self.assertEqual(self.call("history", self.owner)["items"], [other])
        args = dict(id=item["id"], confirm=True)
        self.reject(404, self.call, "withdraw", self.owner, **args)
        self.reject(400, self.call, "withdraw", id=item["id"], confirm=1)
        self.clock.return_value = 1010
        self.assertEqual(self.call("withdraw", **args), dict(id=item["id"], withdrawn=1010))
        self.space = Workspace(self.root / "db", "cloud")
        self.clock.return_value = 2000
        self.assertEqual(self.call("withdraw", **args)["withdrawn"], 1010)
        self.assertEqual(self.call("publish", **self.payload), dict(item, withdrawn=1010))
        self.reject(409, self.call, "publish", **dict(self.payload, text="changed"))
        self.assertEqual(self.call("history"), dict(items=[dict(item, withdrawn=1010)], next=None))
        self.assertEqual(self.call("list")["items"], [other])

    def test_pages(self):
        items = [self.call("publish", **dict(self.payload, request=str(i)))
                 for i in range(publications.PAGE + 1)]
        for action in ("history", "list"):
            first = self.call(action)
            self.assertEqual(first["items"], items[:0:-1])
            self.assertEqual(self.call(action, before=first["next"]), dict(items=items[:1], next=None))

    def test_long_articles_end_a_page_early(self):
        for i in range(5):
            self.call("publish", **dict(self.payload, request=str(i), kind="clip", text=str(i) * publications.LIMIT))
        for action in ("history", "list"):
            seen, before = [], {}
            while True:
                page = self.call(action, **before)
                self.assertLessEqual(sum(len(item["text"]) for item in page["items"]), publications.PAGE_TEXT)
                seen += [item["text"][0] for item in page["items"]]
                if page["next"] is None:
                    break
                before = dict(before=page["next"])
            self.assertEqual("".join(seen), "43210")

    def test_validation_and_audit(self):
        for change in [dict(confirm=False), dict(confirm=1), dict(kind="team"), dict(text=" "),
                       dict(kind="annotation", text="x"*50001), dict(kind="clip", text="x"*300001), dict(title="\ud800"), dict(nickname="a\nb"),
                       dict(request=""), dict(author="owner"), dict(title="a\0b")]:
            self.reject(400, self.call, "publish", **dict(self.payload, **change))
        for value in (None, True, -1, 0, 1.1, 2**63, "2"):
            self.reject(400, self.call, "history", before=value)
        self.reject(400, self.call, "list", author="owner")
        self.reject(403, self.call, "publish", "bad", **self.payload)
        self.assertEqual(self.call("list")["items"], [])
        with self.space.transaction() as c:
            rows = list(map(tuple, c.execute("SELECT result,target FROM audit WHERE action='publication_publish'")))
        self.assertCountEqual(rows, [("failed", "")]*11 + [("denied", "")])

    def test_permissions(self):
        pair = self.space.call("pair", self.member, {})["pairing"]
        device = self.space.call("redeem", pair, dict(label="test"))["token"]
        team = Workspace(self.root / "team", "team", self.owner)
        local = Workspace(self.root / "local", "local", self.owner)
        for space, token in [(team, self.owner), (team, self.join(team, "member")), (local, self.owner),
                             (self.space, self.join(self.space, "guest")), (self.space, device)]:
            self.assertFalse(space.call("capabilities", token, {})["publicationHistory"])
            for op in publications.OPERATIONS:
                self.reject(403, space.call, op, token, {})
        self.call("publish", **self.payload)
        self.assertTrue(self.call("list", self.owner)["items"])
        self.space.call("account_delete_request", self.member, dict(primaryToken=self.member, confirm=True))
        for now, state in [(1000, "pending"), (1000+account.WAIT, "frozen"), (1001, "frozen")]:
            self.clock.return_value = now
            caps = self.space.call("capabilities", self.member, {})
            self.assertFalse(self.call("list", self.owner)["items"])
            self.assertEqual(caps["deletionState"], state)
            self.assertFalse(caps["publicationHistory"])
            for op in publications.OPERATIONS:
                self.reject(403, self.space.call, op, self.member, {})
