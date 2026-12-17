import ssl
import secrets
import subprocess
import tempfile
import threading
import unittest
from pathlib import Path

from packages.foundation.client import Connection
from packages.foundation.workspace import Problem
from servers.service import service, listener, Session


class Cloud(unittest.TestCase):
    def setUp(self):
        self.root = Path(self.enterContext(tempfile.TemporaryDirectory()))
        self.admin = self.enterContext(service(self.root, "cloud", initialize=True, quota=1))
        self.space = self.admin.workspace
        self.space.enabled = True
        self.member = Session(self.space, self.space.call(
            "join", self.admin("invite", role="member")["invitation"], {})["token"])

    def test_rotate(self):
        device = self.space.call("redeem", self.member("pair")["pairing"], {"label":"Laptop"})
        ticket = self.member("pair")
        token = secrets.token_urlsafe(32)
        with self.assertRaisesRegex(Problem, "primary_only"):
            self.space.call("rotate", device["token"], {"next":token})
        self.member("rotate", next=token)
        for key in (self.member.token, device["token"]):
            with self.assertRaises(Problem):
                self.space.call("search", key, {})
        with self.assertRaises(Problem):
            self.space.call("redeem", ticket["pairing"], {"label":"Laptop"})
        self.assertEqual(self.space.call("capabilities", token, {})["role"], "member")

    def test_usage(self):
        payload = dict(video="abcdefghijk", allowAudio=True)
        self.assertEqual(self.member("preview",**payload)["result"], "private")
        self.assertFalse(self.member("jobs")["items"])
        key = self.member("submit",request="abc",**payload)["id"]
        self.assertEqual(self.member("capabilities")["remaining"],0)
        self.assertEqual(self.member("jobs")["items"][0]["id"], key)
        with self.assertRaisesRegex(Problem, "quota_exhausted"):
            self.member("submit",request="other",**payload)
        self.assertFalse(self.admin("jobs")["items"])
        self.assertEqual(self.admin("capabilities")["remaining"],1)
        self.assertEqual(self.member("submit",request="abc",**payload)["id"],key)

    def test_result_owner(self):
        job = self.member("submit", video="abcdefghijk", request="1")
        self.space.step(lambda _: dict(source="youtube", transcript="private text", highlights="highlights"))
        self.space.step(lambda _: dict(summary="private result"))
        self.assertEqual(self.member("status", id=job["id"])["state"],"done")
        with self.assertRaisesRegex(Problem,"unknown_job"):
            self.admin("status", id=job["id"])

    def test_tls(self):
        key, cert = self.root/"key.pem", self.root/"cert.pem"
        subprocess.run(["openssl","req","-x509","-newkey","rsa:2048","-nodes","-days","1",
                        "-subj","/CN=localhost","-addext","subjectAltName=IP:127.0.0.1",
                        "-keyout",key,"-out",cert], check=True, capture_output=True)
        server = self.enterContext(listener(self.space, 0, cert=cert, key=key))
        t = threading.Thread(target=server.serve_forever)
        t.start()
        self.addCleanup(t.join)
        self.addCleanup(server.shutdown)
        tls = ssl.create_default_context(cafile=str(cert))
        call = Connection(server.server_port,self.member.token,tls=tls)
        self.assertEqual(call("capabilities")["service"], "cloud")
        with self.assertRaises(ssl.SSLCertVerificationError):
            Connection(server.server_port,self.member.token,tls=ssl.create_default_context())("search")
