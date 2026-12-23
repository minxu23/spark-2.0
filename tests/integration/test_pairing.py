"""Pairing with confirmation, lost replies and the local network entry. Synthetic accounts only."""
import hashlib
import http.client
import json
import secrets
import socket
import sqlite3
import ssl
import tempfile
import unittest
from pathlib import Path
from types import SimpleNamespace
from unittest.mock import patch

from packages.foundation import workspace
from packages.foundation.workspace import Problem, Workspace, fingerprint
from servers import transport
from servers.service import listener, phone_listener, service

DOC = {"kind": "doc", "id": "pairing-doc"}
READS = [("capabilities", {}), ("shelf", {}), ("reader", DOC), ("read", {"id": DOC["id"]}),
         ("search", {}), ("jobs", {}), ("devices", {}), ("pair", {})]


class Pairing(unittest.TestCase):
    mode = "team"

    def setUp(self):
        self.now = 1_800_000_000
        self.enterContext(patch.object(workspace, "time", SimpleNamespace(time=lambda: self.now)))
        self.root = Path(self.enterContext(tempfile.TemporaryDirectory(prefix="spark-pairing-")))
        self.owner = secrets.token_urlsafe(32)
        self.space = Workspace(self.root / "workspace.sqlite", self.mode, owner=self.owner)
        self.primary = self.call("join", self.call("invite", self.owner, role="member")["invitation"])["token"]
        self.call("put", self.primary, id=DOC["id"], title="合成资料", body="正文", base=0, request="put")

    def call(self, operation, token, **data):
        return self.space.call(operation, token, data)

    def reject(self, code, reason, operation, token, **data):
        with self.assertRaises(Problem) as caught:
            self.call(operation, token, **data)
        self.assertEqual((caught.exception.code, caught.exception.reason), (code, reason), operation)

    def ticket(self):
        ticket = self.call("pair", self.primary, confirm=True)
        self.assertIs(ticket["confirm"], True)
        self.assertEqual(ticket["expires"], self.now + 300)
        return ticket

    def scan(self, ticket, **extra):
        return self.call("redeem", ticket["pairing"], label="合成手机", **extra)

    def waiting(self):
        return self.call("devices", self.primary)["requests"]

    def actions(self):
        with sqlite3.connect(self.root / "workspace.sqlite") as db:
            return [row[0] for row in db.execute("SELECT action FROM audit WHERE result='success' ORDER BY seq")]

    def test_nothing_opens_until_the_page_allows_it(self):
        ticket = self.ticket()
        phone = self.scan(ticket)
        self.assertEqual((phone["id"], phone["state"], phone["service"]), (ticket["id"], "waiting", self.mode))
        self.assertRegex(phone["digits"], r"^\d{4}$")
        self.assertEqual(phone["expires"], self.now + 300)
        for operation, data in READS:
            self.reject(403, "pairing_pending", operation, phone["token"], **data)
        self.reject(403, "pairing_used", "redeem", ticket["pairing"], label="抢先的手机")
        self.assertEqual(self.waiting(), [dict(id=phone["id"], label="合成手机", digits=phone["digits"],
                                              expires=phone["expires"])])
        self.assertEqual(self.call("devices", self.primary)["items"], [])
        self.assertEqual(self.call("pair_status", phone["token"])["state"], "waiting")

        self.now += 200
        self.assertEqual(self.call("pair_allow", self.primary, id=phone["id"]), {"state": "allowed"})
        self.assertEqual(self.call("pair_allow", self.primary, id=phone["id"]), {"state": "allowed"})
        self.reject(409, "already_answered", "pair_deny", self.primary, id=phone["id"])
        self.assertEqual(self.waiting(), [])
        # The thirty days start with the answer.
        expires = self.now + 30 * 86400
        self.assertEqual(self.call("devices", self.primary)["items"],
                         [dict(id=phone["id"], label="合成手机", expires=expires)])
        self.assertEqual(self.call("pair_status", phone["token"]),
                         dict(id=phone["id"], state="allowed", expires=expires, service=self.mode))
        self.assertTrue(self.call("capabilities", phone["token"])["paired"])
        self.assertEqual(self.call("reader", phone["token"], **DOC)["body"], "正文")
        self.reject(403, "pairing_used", "redeem", ticket["pairing"], label="再扫一次")
        # Cleaning up the answered request must not retire the live credential.
        self.now += 400
        self.assertEqual(self.call("reader", phone["token"], **DOC)["body"], "正文")
        self.reject(403, "invalid_pairing", "redeem", ticket["pairing"], label="再扫一次")
        self.assertEqual([a for a in self.actions() if a.startswith("pair")], ["pair", "pair_request", "paired"])

    def test_denied_expired_and_replaced_requests_stay_closed(self):
        denied = self.scan(self.ticket())
        self.assertEqual(self.call("pair_deny", self.primary, id=denied["id"]), {"state": "denied"})
        self.assertEqual(self.call("pair_status", denied["token"])["state"], "denied")
        self.reject(403, "pairing_pending", "shelf", denied["token"])
        self.reject(409, "already_answered", "pair_allow", self.primary, id=denied["id"])
        # The answer survives a new code, so that the phone can still learn it.
        late = self.scan(self.ticket())
        self.assertEqual(self.call("pair_status", denied["token"])["state"], "denied")
        self.now = late["expires"]
        self.reject(404, "unknown_device", "pair_allow", self.primary, id=late["id"])
        self.reject(403, "access_denied", "pair_status", late["token"])
        self.assertEqual(self.waiting(), [])

        replaced = self.scan(self.ticket())
        code = self.ticket()
        self.reject(403, "access_denied", "pair_status", replaced["token"])
        self.reject(404, "unknown_device", "pair_allow", self.primary, id=replaced["id"])
        self.call("pair", self.primary)  # An older page replaces a newer page's code as well.
        self.reject(403, "invalid_pairing", "redeem", code["pairing"], label="迟到的手机")
        unscanned = self.ticket()
        self.reject(404, "unknown_device", "pair_allow", self.primary, id=unscanned["id"])
        self.assertEqual(self.call("unpair", self.primary, id=unscanned["id"]), {"revoked": True})
        self.reject(403, "invalid_pairing", "redeem", unscanned["pairing"], label="撤销后")

    def test_only_the_same_member_can_answer(self):
        phone = self.scan(self.ticket())
        other = self.call("join", self.call("invite", self.owner, role="member")["invitation"])["token"]
        guest = self.call("join", self.call("invite", self.owner, role="guest")["invitation"])["token"]
        older = self.call("redeem", self.call("pair", other)["pairing"], label="别人的手机")["token"]
        for operation in ("pair_allow", "pair_deny"):
            for token in (self.owner, other):
                self.reject(404, "unknown_device", operation, token, id=phone["id"])
            self.reject(403, "read_only", operation, guest, id=phone["id"])
            self.reject(403, "primary_only", operation, older, id=phone["id"])
            self.reject(403, "pairing_pending", operation, phone["token"], id=phone["id"])
        self.assertEqual(self.call("devices", other)["requests"], [])
        self.call("pair_allow", self.primary, id=phone["id"])
        self.reject(403, "primary_only", "pair_allow", phone["token"], id=phone["id"])

    def test_a_phone_can_leave_but_not_remove_others(self):
        first = self.scan(self.ticket())
        self.call("pair_allow", self.primary, id=first["id"])
        second = self.scan(self.ticket())
        self.assertEqual(self.call("pair_leave", second["token"], id=first["id"]), {"revoked": True})
        self.reject(403, "access_denied", "pair_status", second["token"])
        self.assertEqual(self.call("pair_status", first["token"])["state"], "allowed")
        self.assertEqual(self.call("pair_leave", first["token"]), {"revoked": True})
        self.reject(403, "access_denied", "capabilities", first["token"])
        self.reject(403, "access_denied", "pair_leave", self.primary)
        self.assertEqual(self.call("devices", self.primary), {"items": [], "requests": []})

    def test_revoking_the_member_closes_waiting_and_allowed_phones(self):
        allowed = self.scan(self.ticket())
        self.call("pair_allow", self.primary, id=allowed["id"])
        waiting = self.scan(self.ticket())
        me = self.call("capabilities", self.primary)["member"]
        self.call("revoke", self.owner, id=me)
        for phone in (allowed, waiting):
            self.reject(403, "access_denied", "pair_status", phone["token"])
            self.reject(403, "access_denied", "capabilities", phone["token"])
        with sqlite3.connect(self.root / "workspace.sqlite") as db:
            retired = {row[0] for row in db.execute("SELECT token FROM retired_tokens")}
        self.assertLessEqual({fingerprint(allowed["token"]), fingerprint(waiting["token"])}, retired)

    def test_lost_replies_can_be_checked_with_a_chosen_credential(self):
        chosen = secrets.token_urlsafe(32)
        ticket = self.ticket()
        self.reject(403, "access_denied", "pair_status", chosen)
        self.reject(400, "invalid_request", "redeem", ticket["pairing"], label="手机", next="short")
        self.assertEqual(self.scan(ticket, next=chosen)["token"], chosen)
        self.assertEqual(self.call("pair_status", chosen)["state"], "waiting")
        self.reject(409, "invalid_credential", "redeem", self.ticket()["pairing"], label="手机", next=chosen)

        invitation = self.call("invite", self.owner, role="member")["invitation"]
        member = secrets.token_urlsafe(32)
        self.reject(409, "invalid_credential", "join", invitation, next=self.primary)
        receipt = self.call("join", invitation, next=member)
        self.assertEqual(receipt["token"], member)
        self.assertEqual(self.call("capabilities", member)["member"], receipt["id"])
        self.reject(403, "invalid_invitation", "join", invitation, next=secrets.token_urlsafe(32))

    def test_an_existing_database_keeps_its_devices_and_codes(self):
        device = self.call("redeem", self.call("pair", self.primary)["pairing"], label="旧设备")
        code = self.call("pair", self.primary)
        self.assertNotIn("confirm", code)
        path = self.root / "workspace.sqlite"
        with sqlite3.connect(path) as db:  # Return to the tables of a database made before this change.
            db.execute("DROP TABLE pair_requests")
        for _ in range(2):
            self.space = Workspace(path, self.mode)
        self.assertEqual(self.call("reader", device["token"], **DOC)["body"], "正文")
        later = self.call("redeem", code["pairing"], label="旧码")
        self.assertNotIn("state", later)
        self.assertTrue(self.call("capabilities", later["token"])["paired"])
        self.assertEqual(self.call("pair_status", later["token"])["state"], "allowed")
        phone = self.scan(self.ticket())
        self.call("pair_allow", self.primary, id=phone["id"])
        self.assertEqual(len(self.call("devices", self.primary)["items"]), 3)


class CloudPairing(Pairing):
    mode = "cloud"

    def test_an_account_waiting_for_deletion_closes_its_phone(self):
        phone = self.scan(self.ticket())
        self.call("pair_allow", self.primary, id=phone["id"])
        self.call("account_delete_request", self.primary, primaryToken=self.primary, confirm=True)
        self.reject(403, "account_pending", "shelf", phone["token"])
        self.reject(403, "access_denied", "pair_status", phone["token"])


class PhoneEntry(unittest.TestCase):
    def post(self, address, context, operation, token, **data):
        connection = http.client.HTTPSConnection(*address, context=context, timeout=5) if context else \
            http.client.HTTPConnection(*address, timeout=5)
        try:
            connection.request("POST", "/v1/" + operation, json.dumps(data),
                               {"Authorization": "Bearer " + token, "Content-Type": "application/json"})
            with connection.getresponse() as response:
                return response.status, json.load(response)
        finally:
            connection.close()

    def test_phones_get_the_fingerprint_of_the_served_certificate(self):
        import threading
        root = Path(self.enterContext(tempfile.TemporaryDirectory(prefix="spark-phone-"))) / "state"
        with service(root, "team", initialize=True) as session, listener(session.workspace, 0) as local:
            thread = threading.Thread(target=local.serve_forever)
            thread.start()
            try:
                self.assertNotIn("cert", self.post(local.server_address, None, "pair", session.token, confirm=True)[1])
                with phone_listener(session.workspace, root, 0, local) as phones:
                    port = phones.server_address[1]
                    status, ticket = self.post(local.server_address, None, "pair", session.token, confirm=True)
                    self.assertEqual(status, 200)
                    self.assertTrue(all(at.startswith("https://") and at.endswith(f":{port}") for at in ticket["at"]))
                    self.assertLessEqual(len(ticket["at"]), 4)
                    loose = ssl.create_default_context()
                    loose.check_hostname, loose.verify_mode = False, ssl.CERT_NONE
                    with socket.create_connection(("127.0.0.1", port), 5) as raw, loose.wrap_socket(raw) as tls:
                        served = hashlib.sha256(tls.getpeercert(binary_form=True)).hexdigest()
                    self.assertEqual(ticket["cert"], served)
                    with self.assertRaises(ssl.SSLCertVerificationError):
                        self.post(("127.0.0.1", port), ssl.create_default_context(), "redeem", ticket["pairing"], label="手机")
                    status, phone = self.post(("127.0.0.1", port), loose, "redeem", ticket["pairing"], label="手机")
                    self.assertEqual((status, phone["state"]), (200, "waiting"))
                    # An older page gets the reply it knows.
                    self.assertEqual(set(self.post(local.server_address, None, "pair", session.token)[1]),
                                     {"id", "pairing", "expires"})
                self.assertNotIn("cert", self.post(local.server_address, None, "pair", session.token, confirm=True)[1])
            finally:
                local.shutdown()
                thread.join()
        first = transport.phone_certificate(root)
        self.assertEqual(first[2], served)
        self.assertFalse(first[1].stat().st_mode & 0o077)
        first[0].write_text("damaged")
        with self.assertRaises(Problem):
            transport.phone_certificate(root)
        first[0].unlink()
        with self.assertRaises(Problem):
            transport.phone_certificate(root)

    def test_cloud_never_opens_a_local_entry(self):
        root = Path(self.enterContext(tempfile.TemporaryDirectory(prefix="spark-phone-"))) / "state"
        with service(root, "cloud", initialize=True) as session, listener(session.workspace, 0) as local:
            with self.assertRaises(Problem):
                self.enterContext(phone_listener(session.workspace, root, 0, local))
            self.assertFalse((root / "phone.key").exists())


if __name__ == "__main__":
    unittest.main()
