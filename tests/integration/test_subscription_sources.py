from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
import secrets
import tempfile
from threading import Barrier, Thread
import unittest
from unittest.mock import patch

from packages.foundation.workspace import Problem, Workspace
from packages.foundation.client import Connection
from servers.service import Session, listener


class SubscriptionSourcesCases:
    def setUp(self):
        root = Path(self.enterContext(tempfile.TemporaryDirectory()))
        token = secrets.token_urlsafe(32)
        self.space = Workspace(root / "service.sqlite", self.mode, owner=token)
        self.owner = Session(self.space, token)
        self.member = self.join("member")
        self.source = dict(name="节目订阅", kind="podcast", url="https://feeds.example.invalid/show.xml")

    def join(self, role):
        invitation = self.owner("invite", role=role)["invitation"]
        account = self.space.call("join", invitation, {})
        return Session(self.space, account["token"])

    def pair(self, session):
        pairing = session("pair")["pairing"]
        device = self.space.call("redeem", pairing, {"label": "Test device"})
        return Session(self.space, device["token"])

    def assert_problem(self, code, session, operation, **data):
        with self.assertRaises(Problem) as error:
            session(operation, **data)
        self.assertEqual(error.exception.code, code, error.exception.reason)

    def test_lifecycle_and_response_shape(self):
        for session in (self.owner, self.member):
            with self.subTest(role=session("capabilities")["role"]):
                self.assertEqual(session("subscription_sources"), {"sources": []})
                source = session("subscription_save", **self.source)
                self.assertEqual(set(source), {"id", "revision", "name", "kind", "url", "group", "meeting"})
                self.assertIs(source["meeting"], False)
                self.assertIsInstance(source["id"], str)
                self.assertTrue(source["id"])
                self.assertIs(type(source["revision"]), int)
                self.assertEqual(source["revision"], 1)
                self.assertEqual({key: source[key] for key in self.source}, self.source)
                self.assertEqual(session("subscription_sources"), {"sources": [source]})

                updated = session("subscription_save", id=source["id"], revision=1,
                                  name="新名称", group="每周")
                self.assertEqual(updated, dict(source, revision=2, name="新名称", group="每周"))
                self.assertEqual(session("subscription_sources"), {"sources": [updated]})
                self.assertEqual(session("subscription_unsubscribe", id=source["id"], revision=2),
                                 {"unsubscribed": True})
                self.assertEqual(session("subscription_sources"), {"sources": []})
                self.assert_problem(404, session, "subscription_unsubscribe", id=source["id"], revision=2)

    def test_capability_and_authorization_use_authenticated_identity(self):
        source = self.owner("subscription_save", **self.source)
        for session in (self.owner, self.member):
            self.assertIs(session("capabilities").get("subscriptionSources"), True)

        for label, session in (("guest", self.join("guest")),
                               ("paired owner", self.pair(self.owner)),
                               ("paired member", self.pair(self.member)),
                               ("unrecognized token", Session(self.space, secrets.token_urlsafe(32)))):
            with self.subTest(identity=label):
                if label != "unrecognized token":
                    self.assertIs(session("capabilities").get("subscriptionSources"), False)
                self.assert_problem(403, session, "subscription_sources")
                self.assert_problem(403, session, "subscription_save", **self.source)
                self.assert_problem(403, session, "subscription_save", id=source["id"], revision=1,
                                    name="Forbidden", group="Forbidden")
                self.assert_problem(403, session, "subscription_unsubscribe", id=source["id"], revision=1)
        self.assertEqual(self.owner("subscription_sources"), {"sources": [source]})
        self.assertEqual(self.member("subscription_sources"), {"sources": []})

    def test_sources_are_private_to_each_member(self):
        sessions = (self.owner, self.member, self.join("member"))
        sources = [session("subscription_save", **self.source) for session in sessions]
        self.assertEqual(len({source["id"] for source in sources}), len(sources))

        for session, own_source in zip(sessions, sources):
            foreign_ids = [source["id"] for source in sources if source is not own_source]
            for target in (*foreign_ids, "0" * 32):
                with self.subTest(role=session("capabilities")["role"], target=target):
                    self.assert_problem(404, session, "subscription_save", id=target, revision=1,
                                        name="Forbidden", group="Forbidden")
                    self.assert_problem(404, session, "subscription_unsubscribe", id=target, revision=1)
        for session, source in zip(sessions, sources):
            self.assertEqual(session("subscription_sources"), {"sources": [source]})

    def test_invalid_create_payloads_leave_list_unchanged(self):
        for field in ("name", "kind", "url"):
            data = self.source.copy()
            del data[field]
            with self.subTest(missing=field):
                self.assert_problem(400, self.member, "subscription_save", **data)

        invalid = (
            ("name", ""), ("name", "   "), ("name", 7), ("kind", "video"), ("group", []),
            ("url", 7), ("url", "http://feeds.example.invalid/show.xml"),
            ("url", "https:///show.xml"), ("url", "//feeds.example.invalid/show.xml"),
            ("url", "https://example-user@feeds.example.invalid/show.xml"),
            ("url", "https://example-user:example-password@feeds.example.invalid/show.xml"),
            ("url", "https://feeds.example.invalid/show.xml#episode"),
        )
        for field, value in invalid:
            with self.subTest(field=field, value=value):
                self.assert_problem(400, self.member, "subscription_save", **dict(self.source, **{field: value}))
        self.assertEqual(self.member("subscription_sources"), {"sources": []})

    def test_loopback_client(self):
        server = self.enterContext(listener(self.space, 0))
        thread = Thread(target=server.serve_forever, args=(0.02,))
        thread.start()
        self.addCleanup(thread.join)
        self.addCleanup(server.shutdown)
        call = Connection(server.server_port, self.member.token)
        self.assertTrue(call("capabilities")["subscriptionSources"])
        item = call("subscription_save", **self.source)
        self.assertEqual(call("subscription_sources"), {"sources": [item]})
        self.assertEqual(self.owner("subscription_sources"), {"sources": []})
        call("subscription_unsubscribe", id=item["id"], revision=1)
        self.assertEqual(call("subscription_sources"), {"sources": []})

    def test_revocation_blocks_existing_list_and_edits(self):
        source = self.member("subscription_save", **self.source)
        self.owner("revoke", id=self.member("capabilities")["member"])
        self.assert_problem(403, self.member, "subscription_sources")
        self.assert_problem(403, self.member, "subscription_unsubscribe", id=source["id"], revision=1)

    def test_host_and_escape_validation(self):
        for url in ("https://bad_host/", "https://faß.de/", "https://bad<host/feed",
                    "https://example.invalid/%ZZ", "https://[::1]suffix/", "https://-bad.invalid/"):
            with self.subTest(url=url):
                self.assert_problem(400, self.member, "subscription_save", **dict(self.source, url=url))
        self.member("subscription_save", **self.source)
        alternative = dict(self.source, url="https://FEEDS.example.invalid.:443/show.xml")
        self.assert_problem(409, self.member, "subscription_save", **alternative)

    def test_sources_that_cannot_be_read(self):
        for url in ("https://skyfall.dev/rss.xml", "https://www.chadnauseam.com/feed", "https://DANIELWIRTZ.com./rss",
                    "https://venturebeat.com/feed/"):
            with self.subTest(url=url), self.assertRaises(Problem) as refused:
                self.member("subscription_save", **dict(self.source, url=url))
            self.assertEqual((refused.exception.code, refused.exception.reason), (409, "source_unreadable"))
        for url in ("https://www.fastcompany.com/rss", "https://pub.towardsai.net/feed", "https://notskyfall.dev/rss"):
            self.member("subscription_save", **dict(self.source, url=url))
        listed = {row["url"]: row["limited"] for row in self.member("subscription_inbox")["sources"]}
        self.assertEqual(listed, {"https://www.fastcompany.com/rss": True, "https://pub.towardsai.net/feed": True,
                                  "https://notskyfall.dev/rss": False})

    def test_duplicate_url_is_scoped_by_kind(self):
        podcast = self.owner("subscription_save", **dict(self.source, group="每周"))
        self.assertEqual(podcast["group"], "每周")
        info = self.owner("subscription_save", **dict(self.source, name="信息源", kind="info"))
        self.assertEqual(info["kind"], "info")
        self.assertEqual(info["url"], podcast["url"])
        self.assertNotEqual(info["id"], podcast["id"])
        for source in (podcast, info):
            with self.subTest(kind=source["kind"]):
                self.assert_problem(409, self.owner, "subscription_save",
                                    **dict(self.source, kind=source["kind"], name="重复来源"))
        self.assertCountEqual(self.owner("subscription_sources")["sources"], [podcast, info])

    def test_concurrent_updates_and_stale_delete(self):
        source = self.member("subscription_save", **self.source)
        barrier = Barrier(2)

        def rename(name):
            session = Session(self.space, self.member.token)
            barrier.wait(timeout=5)
            try:
                return session("subscription_save", id=source["id"], revision=1, name=name, group="每周")
            except Problem as error:
                return error.code

        with ThreadPoolExecutor(max_workers=2) as pool:
            results = list(pool.map(rename, ("名称甲", "名称乙")))
        self.assertEqual(results.count(409), 1, results)
        updated = next(result for result in results if result != 409)
        self.assertIn(updated["name"], ("名称甲", "名称乙"))
        self.assertEqual(updated, dict(source, revision=2, name=updated["name"], group="每周"))
        self.assert_problem(409, self.member, "subscription_save", id=source["id"], revision=1,
                            name="Stale", group="Stale")
        self.assert_problem(409, self.member, "subscription_unsubscribe", id=source["id"], revision=1)
        self.assertEqual(self.member("subscription_sources"), {"sources": [updated]})
        self.assertEqual(self.member("subscription_unsubscribe", id=source["id"], revision=2),
                         {"unsubscribed": True})

    def test_mutations_roll_back_on_failure_after_dispatch(self):
        class SimulatedFailure(Exception):
            pass

        source = self.owner("subscription_save", **self.source)
        dispatch = self.space.dispatch

        def fail_after_dispatch(*args, **kwargs):
            dispatch(*args, **kwargs)
            raise SimulatedFailure

        mutations = (
            ("subscription_save", dict(self.source, kind="info")),
            ("subscription_save", dict(id=source["id"], revision=1, name="修改后", group="修改后")),
            ("subscription_unsubscribe", dict(id=source["id"], revision=1)),
        )
        for operation, data in mutations:
            with self.subTest(operation=operation, data=data):
                with patch.object(self.space, "dispatch", side_effect=fail_after_dispatch):
                    with self.assertRaises(SimulatedFailure):
                        self.owner(operation, **data)
                self.assertEqual(self.owner("subscription_sources"), {"sources": [source]})
        retried = self.owner("subscription_save", **dict(self.source, kind="info"))
        self.assertEqual(retried["revision"], 1)


class TeamSubscriptionSources(SubscriptionSourcesCases, unittest.TestCase):
    mode = "team"


class CloudSubscriptionSources(SubscriptionSourcesCases, unittest.TestCase):
    mode = "cloud"
