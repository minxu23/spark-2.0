import base64
import hashlib
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch

from packages.foundation.client import Replica
from packages.foundation.workspace import Problem
from servers.service import Session, listener, service


class Team(unittest.TestCase):
    def setUp(self):
        self.root = Path(self.enterContext(tempfile.TemporaryDirectory()))
        self.admin = self.enterContext(service(self.root, "team", initialize=True))
        self.space = self.admin.workspace

    def test_devices(self):
        key = self.admin("pair")["pairing"]
        args = ("redeem", key, dict(label="Mac"))
        device = self.space.call(*args)
        with self.assertRaises(Problem):
            self.space.call(*args)
        session = Session(self.space, device["token"])
        self.assertTrue(session("capabilities")["paired"])
        for op in ("invite", "devices", "pair", "audit", "revoke"):
            with self.assertRaisesRegex(Problem, "primary_only"):
                session(op)
        self.admin("unpair", id=device["id"])
        with self.assertRaisesRegex(Problem, "access_denied"):
            session("pull")
        ticket = self.admin("pair")
        with patch("time.time", return_value=ticket["expires"]), self.assertRaises(Problem):
            self.space.call("redeem", ticket["pairing"], dict(label="Later"))

    def test_tls_required(self):
        with self.assertRaisesRegex(Problem,"tls_required"):
            listener(self.space,0,host="0.0.0.0")

    def test_bulk_grant_and_archive(self):
        members = [self.space.call("join",self.admin("invite",role="guest")["invitation"],{}) for _ in range(2)]
        self.admin("put",id="doc",title="A",body="body",base=0,request="1")
        self.admin("share",id="doc",rev=1,scope="member",members=[x["id"] for x in members])
        for member in members:
            self.assertEqual(self.space.call("read",member["token"],dict(id="doc"))["body"],"body")
        self.admin("archive",id="doc",rev=2)
        replay = self.admin("put",id="doc",title="A",body="body",base=0,request="1")
        self.assertEqual(replay["rev"],1)
        self.assertFalse(self.admin("search")["items"])
        self.admin("restore",id="doc",rev=3)
        for member in members:
            with self.assertRaises(Problem):
                self.space.call("read",member["token"],dict(id="doc"))

    def test_attachment(self):
        a,b = [Replica(self.root/name,self.admin) for name in ("a","b")]
        for x in (a,b):
            self.addCleanup(x.db.close)
        asset = dict(name="photo.png",data=base64.b64encode(b"1").decode(),sha256=hashlib.sha256(b"1").hexdigest())
        a.edit("doc","A","text",[asset])
        a.sync()
        b.sync()
        self.assertEqual(b.attachments("doc"),[asset])
        self.admin("archive",id="doc",rev=1)
        b.sync()
        with self.assertRaisesRegex(Problem,"archived"):
            b.edit("doc","overwrite","bad",[asset])
        self.assertIsNone(b.draft("doc"))
        self.admin("restore",id="doc",rev=2)
        b.sync()
        self.assertEqual(b.draft("doc")[1],"text")
        for bad in (dict(asset,name="../bad"),dict(asset,sha256="bad")):
            with self.assertRaises(Problem):
                self.admin("put", id="doc", title="B",body="changed",base=3,request="r",attachments=[bad])
        self.assertEqual(self.admin("read",id="doc")["attachments"],[asset])

    def test_version_visibility(self):
        member = self.space.call("join",self.admin("invite",role="member")["invitation"],{})
        session = Session(self.space,member["token"])
        self.admin("put",id="doc",title="A",body="b",base=0,request="1")
        self.admin("share",id="doc",rev=1,scope="team")
        self.assertEqual(session("versions",ids=["doc"]),{"doc":2})
        self.admin("share",id="doc",rev=2,scope="private")
        self.assertFalse(session("versions",ids=["doc"]))
        with self.assertRaises(Problem):
            session("read",id="doc")

    def test_submit_race(self):
        from concurrent.futures import ThreadPoolExecutor
        self.space.enabled = True
        def run(_):
            return self.space.call("submit", self.admin.token, {"video":"abcdefghijk","request":"r"})["id"]
        with ThreadPoolExecutor(max_workers=4) as pool:
            self.assertEqual(len(set(pool.map(run,range(10)))),1)
        self.assertEqual(self.admin("capabilities")["remaining"],99)

    def test_restart(self):
        self.space.enabled = True
        job = self.admin("submit", video="abcdefghijk",request="r")
        self.space.step(lambda _: dict(transcript="safe",source="youtube",highlights="h"))
        with self.space.transaction() as db:
            db.execute("UPDATE jobs SET state='running'")
        self.space.recover()
        failed = self.admin("status",id=job["id"])
        self.assertEqual((failed["error"],failed["transcript"]),("interrupted","safe"))
        self.assertEqual(self.admin("retry",id=job["id"])["stage"],"summarize")

    def test_process_cancellation(self):
        import os
        import time
        from servers.service import worker
        program = self.root / "fixture"
        program.write_text("""#!/bin/sh
echo $$ > "$0.started"
exec /bin/sleep 20
""")
        program.chmod(0o700)
        with service(self.root/"process", "team", initialize=True, execute=worker(program)) as owner:
            key = owner("submit", video="abcdefghijk",request="q")["id"]
            marker = self.root/"fixture.started"
            for _ in range(100):
                if marker.exists() and marker.stat().st_size:
                    break
                time.sleep(0.05)
            pid = int(marker.read_text())
            self.assertEqual(owner("cancel", id=key)["state"],"cancelling")
            for _ in range(100):
                if owner("status", id=key)["state"] == "cancelled":
                    break
                time.sleep(0.05)
            self.assertEqual(owner("status",id=key)["state"],"cancelled")
            with self.assertRaises(ProcessLookupError):
                os.kill(pid, 0)
