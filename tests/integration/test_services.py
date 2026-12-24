import json
import os
import socket
from pathlib import Path
import tempfile
import threading
import time
import unittest
import urllib.request
from unittest.mock import patch

from packages.foundation.client import Connection, Replica, search
from packages.foundation.workspace import Problem
from servers.service import Handler, service, listener, worker, Session


class Services(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name)

    def start(self, mode="team"):
        return self.enterContext(service(self.root / mode, mode, initialize=True))

    def member(self, owner, role="member"):
        token = owner("invite", role=role)["invitation"]
        result = owner.workspace.call("join", token, {})
        with self.assertRaisesRegex(Problem, "invalid_invitation"):
            owner.workspace.call("join", token, {})
        return Session(owner.workspace, result["token"])

    def put(self, call, key="doc"):
        return call("put", id=key, title="Title", body="SECRET", base=0, request=key)

    def test_local(self):
        with service(self.root, "local", initialize=True) as local:
            self.put(local)
            with self.assertRaisesRegex(Problem, "local_only"):
                local("invite", role="member")
            with self.assertRaisesRegex(Problem, "worker_disabled"):
                local("submit")
            with self.assertRaises(BlockingIOError), service(self.root, "local"):
                pass
        with self.assertRaisesRegex(Problem, "closed"):
            local("read", id="doc")
        with service(self.root, "local") as again:
            self.assertEqual(again("read", id="doc")["rev"], 1)

    def test_roles(self):
        owner = self.start()
        member = self.member(owner)
        guest = self.member(owner, "guest")
        self.put(member)
        self.assertFalse(owner("search")["items"])
        member("share", id="doc", rev=1, scope="team")
        self.assertTrue(self.member(owner)("search")["items"])
        self.assertFalse(guest("search")["items"])
        member("share", id="doc", rev=2, scope="member", member=guest("capabilities")["member"], seconds=2)
        self.assertEqual(guest("read", id="doc")["body"], "SECRET")
        with patch("time.time", return_value=9999999999), self.assertRaises(Problem):
            guest("read", id="doc")
        member("put", id="doc", title="edited", body="private", base=3, request="2")
        self.assertFalse(guest("search")["items"])
        owner("revoke", id=member("capabilities")["member"])
        with self.assertRaises(Problem):
            member("search")
        self.assertNotIn("SECRET", json.dumps(owner("audit")))

    def test_stale_share(self):
        team = self.start()
        self.put(team)
        team("share", id="doc", rev=1, scope="team")
        team("share", id="doc", rev=2, scope="private")
        with self.assertRaisesRegex(Problem, "revision_conflict"):
            team("share", id="doc", rev=1, scope="team")
        self.assertFalse(self.member(team)("search")["items"])

    def test_oversize(self):
        team = self.start()
        replica = Replica(self.root / "replica", team)
        self.addCleanup(replica.db.close)
        with self.assertRaisesRegex(Problem, "bad_size"):
            replica.edit("long", "title", "文" * 6000000)
        replica.edit("short", "title", "ok")
        replica.sync()
        self.assertEqual(team("read", id="short")["body"], "ok")

    def test_consumer_recovery(self):
        import sqlite3
        import time
        from packages.foundation.workspace import Workspace
        original = Workspace.step
        def fail_once(space, *arguments):
            if not getattr(space, "injected", False):
                space.injected = True
                raise sqlite3.OperationalError()
            return original(space, *arguments)
        with patch.object(Workspace, "step", fail_once), service(
                self.root, "local", initialize=True, execute=lambda x: dict(error="no_captions")) as owner:
            key = owner("submit", video="abcdefghijk", request="1")["id"]
            for _ in range(60):
                if owner("status", id=key)["state"] == "failed":
                    break
                time.sleep(0.05)
            self.assertEqual(owner("status", id=key)["error"], "no_captions")

    def test_worker_revoke(self):
        team = self.start()
        team.workspace.enabled = True
        member = self.member(team)
        key = member("submit", video="abcdefghijk", request="1")["id"]
        observed = []
        class Probe:
            def run(self, payload, cancelled):
                observed.append(cancelled())
                team("revoke", id=member("capabilities")["member"])
                observed.append(cancelled())
                return dict(error="unavailable")
        team.workspace.step(Probe())
        self.assertEqual(observed, [False, True])
        with team.workspace.transaction() as db:
            self.assertEqual(db.execute("SELECT state FROM jobs WHERE id=?", (key,)).fetchone()[0], "cancelled")

    def test_cloud(self):
        cloud = self.start("cloud")
        self.put(cloud)
        with self.assertRaises(Problem):
            cloud("share", scope="team", id="doc", rev=1)
        invitation = cloud("invite", role="guest")
        cloud("withdraw", id=invitation["id"])
        with self.assertRaises(Problem):
            cloud.workspace.call("join", invitation["invitation"], {})
        self.assertFalse(self.member(cloud)("search")["items"])

    def test_a_slow_reader_receives_the_whole_reply(self):
        team = self.start()
        server = self.enterContext(listener(team.workspace, 0))
        thread = threading.Thread(target=server.serve_forever)
        thread.start()
        self.addCleanup(thread.join)
        self.addCleanup(server.shutdown)
        setup = Handler.setup

        def brief(handler):
            setup(handler)
            handler.connection.settimeout(0.4)
            handler.connection.setsockopt(socket.SOL_SOCKET, socket.SO_SNDBUF, 65536)
        size = 4_000_000
        with patch.object(Handler, "setup", brief), patch.object(team.workspace, "call", return_value={"data": "x" * size}):
            for request in (b"POST /v1/read HTTP/1.0\r\nAuthorization: Bearer x\r\n"
                            b"Content-Type: application/json\r\nContent-Length: 2\r\n\r\n{}",
                            b"GET /subscription.js HTTP/1.0\r\n\r\n"):
                with self.subTest(request=request[:4]), patch.object(Path, "read_bytes", return_value=b"x" * size), socket.socket() as client:
                    client.setsockopt(socket.SOL_SOCKET, socket.SO_RCVBUF, 65536)
                    client.connect(("127.0.0.1", server.server_port))
                    client.sendall(request)
                    received = 0
                    while part := client.recv(65536):
                        received += len(part)
                        time.sleep(0.015)
                    self.assertGreater(received, size)

    def test_tab_icon_follows_the_service(self):
        web = Path(__file__).resolve().parents[2] / "clients/web"
        for mode in ("team", "cloud"):
            with self.subTest(mode=mode), tempfile.TemporaryDirectory() as folder:
                with service(Path(folder) / "state", mode, initialize=True) as session, listener(session.workspace, 0) as server:
                    thread = threading.Thread(target=server.serve_forever)
                    thread.start()
                    try:
                        with urllib.request.urlopen(f"http://127.0.0.1:{server.server_port}/icon.png") as response:
                            self.assertEqual(response.headers["Content-Type"], "image/png")
                            self.assertEqual(response.read(), (web / f"icon-{mode}.png").read_bytes())
                    finally:
                        server.shutdown()
                        thread.join()

    def test_http(self):
        team = self.start()
        server = self.enterContext(listener(team.workspace, 0))
        thread = threading.Thread(target=server.serve_forever)
        thread.start()
        self.addCleanup(thread.join)
        self.addCleanup(server.shutdown)
        port = server.server_port
        call = Connection(port, team.token)
        self.put(call)
        self.assertEqual(call("read", id="doc")["body"], "SECRET")
        with self.assertRaisesRegex(Problem, "access_denied"):
            Connection(port, "wrong")("search")
        import http.client
        conn = http.client.HTTPConnection("127.0.0.1", port)
        self.addCleanup(conn.close)
        conn.request("POST", "/v2/search")
        self.assertEqual(conn.getresponse().status, 400)

    def test_routes(self):
        local, team = self.start("local"), self.start()
        self.put(local)
        self.put(team)
        result = search({"a": local, "b": team, "c": local}, "secret")
        self.assertEqual([x["routes"] for x in result], [["a","c"],["b"]])

    def test_sync(self):
        team = self.start()
        a, b = [Replica(self.root / key, team) for key in ("a","b")]
        for db in (a.db,b.db):
            self.addCleanup(db.close)
        a.edit("doc","title","v1")
        def lost(op, **data):
            result = team(op, **data)
            if op == "put":
                raise TimeoutError()
            return result
        a.call = lost
        with self.assertRaises(TimeoutError):
            a.sync()
        a.call = team
        self.assertFalse(a.sync())
        b.sync()
        self.assertEqual(b.draft("doc"), ("title","v1",1))
        a.edit("doc","title","A")
        b.edit("doc","title","B")
        a.sync()
        self.assertEqual(b.sync(), ["doc"])
        self.assertEqual(b.draft("doc")[1], "B")
        b.resolve("doc", 2, keep_local=True)
        b.sync()
        a.sync()
        self.assertEqual(a.draft("doc"), ("title","B",3))

    def test_jobs(self):
        owner = self.start()
        space = owner.workspace
        space.enabled = True
        member = self.member(owner)
        payload = dict(video="abcdefghijk", request="1")
        key = member("submit", **payload)["id"]
        self.assertEqual(key, member("submit", **payload)["id"])
        with self.assertRaisesRegex(Problem, "request_changed"):
            member("submit", **payload, allowAudio=True)
        with self.assertRaises(Problem):
            owner("status", id=key)
        space.step(lambda _: dict(transcript="original",source="youtube",highlights="one"))
        space.step(lambda _: dict(error="model_unavailable"))
        self.assertEqual(member("status", id=key)["transcript"], "original")
        self.assertEqual(member("retry", id=key)["stage"], "summarize")
        space.step(lambda x: dict(summary=x["transcript"]))
        self.assertEqual(member("status", id=key)["summary"], "original")
        other = member("submit", video=payload["video"], request="2")["id"]
        def cancel(_):
            member("cancel",id=other)
            return dict(error="no_captions")
        space.step(cancel)
        self.assertEqual(member("status", id=other)["state"], "cancelled")
        space.quota = 3
        with self.assertRaisesRegex(Problem, "quota_exhausted"):
            member("retry", id=other)
        space.quota = 10
        member("retry", id=other)
        space.step(lambda _: owner("revoke", id=member("capabilities")["member"]))
        with self.assertRaisesRegex(Problem, "access_denied"):
            member("status", id=other)

    @unittest.skipUnless(os.getenv("SPARK_WORKER_TEST"), "requires built Swift worker")
    def test_worker(self):
        with patch.dict(os.environ, SPARK_EPISODE_MODEL=""):
            execute = worker(os.environ["SPARK_WORKER_TEST"])
        result = execute(dict(version=1, stage="summarize", video="abcdefghijk",
                              transcript="A paragraph of a podcast.", allowAudio=False))
        self.assertEqual(result, {"error":"model_unavailable"})
