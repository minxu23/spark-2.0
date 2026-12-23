import base64
import hashlib
import http.client
import json
import secrets
import socket
import tempfile
import threading
import time
import unittest
from contextlib import ExitStack, contextmanager
from pathlib import Path
from unittest.mock import patch

from packages.foundation.workspace import REJECTIONS_KEPT, Problem, Workspace, fingerprint
from servers.service import Handler, rotate_owner, service
from servers.transport import Listener


class MembershipService(unittest.TestCase):
    def setUp(self):
        self.root = Path(self.enterContext(tempfile.TemporaryDirectory()))

    @contextmanager
    def serve(self, workspace):
        # Exercise HTTP dispatch without opening a listening port.
        with Listener(("127.0.0.1", 0), Handler, bind_and_activate=False) as server:
            server.space = workspace
            server.context = None
            yield server

    def post(self, server, operation, token, **data):
        client, peer = socket.socketpair()
        with client, peer:
            client.settimeout(3)
            connection = http.client.HTTPConnection("127.0.0.1")
            connection.sock = client
            thread = threading.Thread(target=server.process_request_thread, args=(peer, ("127.0.0.1", 0)))
            thread.start()
            try:
                connection.request("POST", "/v1/" + operation, json.dumps(data), {
                    "Authorization": "Bearer " + token,
                    "Content-Type": "application/json",
                })
                with connection.getresponse() as response:
                    self.assertEqual(response.getheader("Cache-Control"), "no-store")
                    return response.status, json.load(response)
            finally:
                connection.close()
                thread.join()

    def test_guest_exact_expiry_is_scoped_to_each_service(self):
        starts = 1000
        denied = (403, {"error": "access_denied"})
        read_only = (403, {"error": "read_only"})
        with patch("packages.foundation.workspace.time.time", return_value=starts) as clock, ExitStack() as stack:
            services = {}
            for mode, duration in (("team", 10), ("cloud", 20)):
                owner = stack.enter_context(service(self.root / mode, mode, initialize=True))
                server = stack.enter_context(self.serve(owner.workspace))

                def call(op, token=owner.token, **data):
                    status, result = self.post(server, op, token, **data)
                    self.assertEqual(status, 200)
                    return result

                invitation = call("invite", role="guest", seconds=duration)
                guest = call("join", invitation["invitation"])
                member = call("join", call("invite", role="member")["invitation"])
                token = guest["token"]
                guest_id = guest["id"]
                self.assertEqual(call("search", token)["items"], [])
                self.assertEqual(call("guest_access", id=guest_id), {"items": [], "other_count": 0})
                for doc in ("single", "short", "team-only", "private"):
                    call("put", id=doc, title=mode + "-" + doc, body="synthetic-body", base=0, request=doc)
                for doc, seconds in (("single", 60), ("short", 5)):
                    call("share", id=doc, rev=1, scope="member", member=guest_id, seconds=seconds)
                if mode == "team":
                    call("share", id="team-only", rev=1, scope="team")
                call("put", member["token"], id="other-share", title="synthetic-private-title",
                     body="synthetic-private-body", base=0, request="other-share")
                call("share", member["token"], id="other-share", rev=1, scope="member", member=guest_id)
                self.assertEqual(call("guest_access", id=guest_id), {"items": [
                    {"id": "short", "title": mode + "-short", "expires": starts + 5},
                    {"id": "single", "title": mode + "-single", "expires": starts + duration},
                ], "other_count": 1})
                self.assertCountEqual([row["id"] for row in call("pull", token)["items"]],
                                      ["single", "short", "other-share"])
                self.assertEqual(call("read", token, id="single")["body"], "synthetic-body")
                for doc in ("team-only", "private"):
                    self.assertEqual(self.post(server, "read", token, id=doc), (404, {"error": "not_found"}))
                for op in ("pair", "jobs", "preview"):
                    self.assertEqual(self.post(server, op, token), read_only)
                self.assertFalse(call("capabilities", token)["episode"])
                for restricted in (token, member["token"]):
                    self.assertEqual(self.post(server, "guest_access", restricted, id=guest_id),
                                     (403, {"error": "owner_only"}))

                early_guest = call("join", call("invite", role="guest", seconds=duration)["invitation"])
                call("share", id="private", rev=1, scope="member", member=early_guest["id"])
                self.assertEqual(call("read", early_guest["token"], id="private")["body"], "synthetic-body")
                call("revoke", id=early_guest["id"])
                self.assertEqual(self.post(server, "read", early_guest["token"], id="private"), denied)
                self.assertEqual(call("guest_access", id=early_guest["id"]), {"items": [], "other_count": 0})
                services[mode] = (owner, server, guest)

            for mode, other in (("team", "cloud"), ("cloud", "team")):
                owner, server, guest = services[mode]
                other_server = services[other][1]
                self.assertEqual(self.post(other_server, "capabilities", guest["token"]), denied)
                self.assertEqual(self.post(other_server, "guest_access", owner.token, id=guest["id"]), denied)

            for mode, deadline in (("team", 1010), ("cloud", 1020)):
                owner, server, guest = services[mode]
                clock.return_value = deadline - 1
                token = guest["token"]
                ids = ["single", "short", "team-only", "private", "other-share"]
                self.assertEqual(self.post(server, "versions", token, ids=ids),
                                 (200, {"single": 2, "other-share": 2}))
                self.assertEqual(self.post(server, "guest_access", owner.token, id=guest["id"]), (200, {
                    "items": [{"id": "single", "title": mode + "-single", "expires": deadline}], "other_count": 1,
                }))
                clock.return_value = deadline

                if mode == "team":
                    _, cloud_server, cloud_guest = services["cloud"]
                    self.assertEqual(self.post(cloud_server, "versions", cloud_guest["token"], ids=["single"]),
                                     (200, {"single": 2}))
                for op, data in (("capabilities", {}), ("read", {"id": "single"}), ("search", {}),
                                 ("pull", {}), ("versions", {"ids": ids})):
                    self.assertEqual(self.post(server, op, token, **data), denied)
                self.assertEqual(self.post(server, "guest_access", owner.token, id=guest["id"]),
                                 (200, {"items": [], "other_count": 0}))
                status, audit = self.post(server, "audit", owner.token)
                self.assertEqual(status, 200)
                expirations = [(e["actor"], e["target"], e["at"], e["result"]) for e in audit["events"]
                               if e["action"] == "guest_expired"]
                self.assertEqual(expirations, [(guest["id"], guest["id"], deadline, "denied")])

    def test_service_requires_primary_owner_credential_before_recovering_work(self):
        with service(self.root, "team", initialize=True) as owner:
            original = owner.token
            invite = owner("invite", role="member")["invitation"]
            member = owner.workspace.call("join", invite, {})
            pairing = owner("pair")["pairing"]
            device = owner.workspace.call("redeem", pairing, {"label": "synthetic-device"})

        credential_file = self.root / "owner.token"
        for account in (member, device):
            credential_file.write_text(account["token"])
            with patch("servers.service.Workspace.recover") as recover:
                with self.assertRaisesRegex(Problem, "owner_primary_required") as error:
                    with service(self.root, "team"):
                        self.fail("Service started without the primary owner")
                self.assertEqual(error.exception.code, 403)
                recover.assert_not_called()

        credential_file.write_text(original)
        with service(self.root, "team") as owner:
            self.assertEqual(owner("capabilities")["role"], "owner")

    def test_owner_credential_is_replaced_only_on_the_host(self):
        for mode in ("team", "cloud"):
            with self.subTest(mode):
                root = self.root / mode
                with service(root, mode, initialize=True) as owner:
                    old = owner.token
                    call = owner.workspace.call
                    member = call("join", owner("invite", role="member")["invitation"], {})
                    device = call("redeem", owner("pair")["pairing"], {"label": "synthetic-device"})
                    waiting = owner("invite", role="member")["invitation"]
                    owner("put", id="kept", title="t", body="kept", base=0, request="1")
                    with self.assertRaisesRegex(Problem, "member_only"):
                        owner("rotate", next=secrets.token_urlsafe(32))
                    with self.assertRaises(BlockingIOError):
                        rotate_owner(root, mode)

                rotate_owner(root, mode)
                self.assertEqual((root / "owner.token").stat().st_mode & 0o777, 0o600)
                self.assertFalse((root / "owner.token.next").exists())
                with service(root, mode) as owner:
                    call = owner.workspace.call
                    self.assertNotEqual(owner.token, old)
                    self.assertEqual(owner("read", id="kept")["body"], "kept")
                    self.assertEqual(call("capabilities", member["token"], {})["member"], member["id"])
                    for token, op in ((old, "capabilities"), (device["token"], "capabilities"), (waiting, "join")):
                        with self.assertRaises(Problem) as error:
                            call(op, token, {})
                        self.assertEqual(error.exception.code, 403)
                    # A retired owner credential can never be issued again.
                    with self.assertRaisesRegex(Problem, "invalid_credential"):
                        call("rotate", member["token"], {"next": old})
                    self.assertIn(("owner", "rotate", "owner", "success"), [
                        (e["actor"], e["action"], e["target"], e["result"]) for e in owner("audit")["events"]])

    def test_interrupted_owner_rotation_keeps_one_working_credential(self):
        with service(self.root, "cloud", initialize=True) as owner:
            old = owner.token
        with patch.object(Workspace, "rotate_owner", side_effect=OSError), self.assertRaises(OSError):
            rotate_owner(self.root, "cloud")
        with service(self.root, "cloud") as owner:
            self.assertEqual(owner.token, old)
        self.assertFalse((self.root / "owner.token.next").exists())

        replacement = secrets.token_urlsafe(32)
        (self.root / "owner.token.next").write_text(replacement)
        (self.root / "owner.token.next").chmod(0o600)
        Workspace(self.root / "service.sqlite", "cloud").rotate_owner(replacement)
        with service(self.root, "cloud") as owner:
            self.assertEqual(owner.token, replacement)
        self.assertEqual((self.root / "owner.token").read_text(), replacement)

    def test_rejected_codes_do_not_grow_the_audit_log(self):
        with service(self.root, "cloud", initialize=True) as owner:
            call = owner.workspace.call

            def reject(op, token, **data):
                with self.assertRaises(Problem):
                    call(op, token, data)

            used = owner("invite", role="member")["invitation"]
            member = call("join", used, {})
            reject("join", used)
            with owner.workspace.transaction() as c:
                # Rows written before this limit existed.
                c.executemany("INSERT INTO audit(actor,action,target,at,result) VALUES('','join','',?,'denied')",
                              [(n,) for n in range(5000)])
                before = c.execute("SELECT count(*) FROM audit WHERE result='success'").fetchone()[0]
            for n in range(REJECTIONS_KEPT + 20):
                reject("join", f"guess-{n}")
                reject("rotate", member["token"], next="short")
            reject("redeem", "guess", label="synthetic-device")
            with owner.workspace.transaction() as c:
                rows = {tuple(row) for row in c.execute("""SELECT actor,action,target!='',count(*) FROM audit
                                                           WHERE result!='success' GROUP BY 1,2,3""")}
                after = c.execute("SELECT count(*) FROM audit WHERE result='success'").fetchone()[0]
                oldest = c.execute("SELECT min(at) FROM audit WHERE action='join' AND target=''").fetchone()[0]
            self.assertEqual(rows, {("", "join", 0, REJECTIONS_KEPT), ("", "join", 1, 1), ("", "redeem", 0, 1),
                                    (member["id"], "rotate", 1, REJECTIONS_KEPT)})
            self.assertEqual(after, before)
            self.assertGreater(oldest, 5000)

    def test_team_revocation_and_recovery_across_service_restart(self):
        first = int(time.time())
        payload = b"synthetic-private-attachment"
        attachment = dict(name="synthetic.txt", data=base64.b64encode(payload).decode(),
                          sha256=hashlib.sha256(payload).hexdigest())
        draft = dict(id="member-draft", title="synthetic-title", body="synthetic-private-body",
                     base=0, request="synthetic-write", attachments=[attachment])
        replacement = secrets.token_urlsafe(32)

        with service(self.root, "team", initialize=True) as owner, self.serve(owner.workspace) as server:
            owner_token = owner.token

            def call(operation, token=owner.token, **data):
                status, result = self.post(server, operation, token, **data)
                self.assertEqual(status, 200)
                return result

            invite = call("invite", role="member")
            member = call("join", invite["invitation"])
            token = member["token"]
            device = call("redeem", call("pair", token)["pairing"], label="synthetic-device")
            pending = call("pair", token)
            receipt = call("put", device["token"], **draft)
            call("share", token, id=draft["id"], rev=receipt["rev"], scope="team")
            self.assertEqual(call("read", id=draft["id"])["attachments"], [attachment])
            call("put", id="owner-grant", title="synthetic-grant", body="synthetic-grant-body",
                 base=0, request="owner-grant")
            call("share", id="owner-grant", rev=1, scope="member", member=member["id"])
            self.assertEqual(call("versions", device["token"], ids=["owner-grant"]), {"owner-grant": 2})

            self.assertEqual(self.post(server, "revoke", device["token"], id=member["id"]),
                             (403, {"error": "primary_only"}))
            self.assertEqual(call("revoke", id=member["id"]), {"revoked": True})
            for revoked in (token, device["token"]):
                for operation, data in (
                    ("search", {"query": draft["body"]}), ("pull", {}),
                    ("versions", {"ids": [draft["id"], "owner-grant"]}),
                    ("read", {"id": draft["id"]}), ("put", draft),
                ):
                    with self.subTest(operation=operation):
                        self.assertEqual(self.post(server, operation, revoked, **data),
                                         (403, {"error": "access_denied"}))
            self.assertEqual(self.post(server, "read", owner.token, id=draft["id"]),
                             (404, {"error": "not_found"}))
            self.assertEqual(call("versions", ids=[draft["id"]]), {})
            withdrawn = call("recover_member", id=member["id"])
            call("withdraw", id=withdrawn["id"])
            ticket = call("recover_member", id=member["id"])

        with service(self.root, "team") as owner, self.serve(owner.workspace) as server:
            def post(operation, token=owner.token, **data):
                return self.post(server, operation, token, **data)

            invalid_recovery = (403, {"error": "invalid_recovery"})
            self.assertEqual(post("recover_join", token, invitation=withdrawn["invitation"], next=replacement),
                             invalid_recovery)
            self.assertEqual(post("recover_join", invitation=ticket["invitation"], next=replacement),
                             invalid_recovery)
            self.assertEqual(post("recover_join", token, invitation=ticket["invitation"], next=replacement),
                             (200, {"id": member["id"], "token": replacement}))
            self.assertEqual(post("recover_join", token, invitation=ticket["invitation"], next=replacement),
                             invalid_recovery)
            self.assertEqual(post("redeem", pending["pairing"], label="synthetic-stale-device"),
                             (403, {"error": "invalid_pairing"}))
            for revoked in (token, device["token"]):
                self.assertEqual(post("capabilities", revoked), (403, {"error": "access_denied"}))

            status, recovered = post("read", replacement, id=draft["id"])
            self.assertEqual(status, 200)
            self.assertEqual((recovered["owner"], recovered["body"], recovered["attachments"]),
                             (member["id"], draft["body"], [attachment]))
            self.assertEqual(post("versions", replacement, ids=["owner-grant"]), (200, {}))
            self.assertEqual(post("devices", replacement), (200, {"items": [], "requests": []}))
            self.assertEqual(post("read", id=draft["id"]), (404, {"error": "not_found"}))
            self.assertEqual(post("audit", replacement), (403, {"error": "owner_only"}))
            status, audit = post("audit")
            self.assertEqual(status, 200)

        events = audit["events"]
        observed = [(row["action"], row["actor"], row["target"], row["result"])
                    for row in reversed(events) if row["action"] in ("revoke", "recover_join", "withdraw")]
        member_id = member["id"]
        self.assertEqual(observed, [
            ("revoke", member_id, member_id, "denied"),
            ("revoke", "owner", member_id, "success"),
            ("withdraw", "owner", withdrawn["id"], "success"),
            ("recover_join", member_id, withdrawn["id"], "denied"),
            ("recover_join", "owner", ticket["id"], "denied"),
            ("recover_join", member_id, ticket["id"], "success"),
            ("recover_join", "", ticket["id"], "denied"),
        ])
        self.assertTrue(all(first <= row["at"] <= int(time.time()) for row in events))
        self.assertEqual([row["seq"] for row in events], sorted({row["seq"] for row in events}, reverse=True))
        serialized = json.dumps(audit)
        for value in (token, owner_token, device["token"], replacement, pending["pairing"],
                      invite["invitation"], ticket["invitation"], withdrawn["invitation"],
                      draft["title"], draft["body"], attachment["data"], "synthetic-device"):
            self.assertNotIn(value, serialized)
            self.assertNotIn(fingerprint(value), serialized)

    def test_cloud_recovery_commit_survives_disconnected_reply(self):
        replacement = secrets.token_urlsafe(32)
        with service(self.root, "cloud", initialize=True) as owner, self.serve(owner.workspace) as server:
            invite = owner("invite", role="member")["invitation"]
            member = owner.workspace.call("join", invite, {})
            owner("revoke", id=member["id"])
            ticket = owner("recover_member", id=member["id"])
            with patch.object(Handler, "end_headers", side_effect=BrokenPipeError), \
                    patch.object(server, "handle_error") as unexpected_error:
                with self.assertRaises(http.client.RemoteDisconnected):
                    self.post(server, "recover_join", member["token"], invitation=ticket["invitation"],
                              next=replacement)
                unexpected_error.assert_not_called()

        with service(self.root, "cloud") as owner, self.serve(owner.workspace) as server:
            status, identity = self.post(server, "capabilities", replacement)
            self.assertEqual((status, identity["service"], identity["member"], identity["paired"]),
                             (200, "cloud", member["id"], False))
            self.assertEqual(self.post(server, "recover_join", member["token"],
                                       invitation=ticket["invitation"], next=replacement),
                             (403, {"error": "invalid_recovery"}))
            self.assertEqual(self.post(server, "capabilities", member["token"]),
                             (403, {"error": "access_denied"}))
            status, audit = self.post(server, "audit", owner.token)
            self.assertEqual(status, 200)
            self.assertEqual(
                [(row["actor"], row["target"], row["result"]) for row in audit["events"]
                 if row["action"] == "recover_join"],
                [("", ticket["id"], "denied"), (member["id"], ticket["id"], "success")],
            )
