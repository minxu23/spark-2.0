import json
import secrets
import sqlite3
import tempfile
import unittest
from concurrent.futures import ThreadPoolExecutor
from contextlib import closing
from io import BytesIO
from pathlib import Path
from unittest.mock import Mock, patch

from packages.foundation.workspace import Problem, Workspace, emit, fingerprint
from servers.service import Handler


class Membership(unittest.TestCase):
    def setUp(self):
        root = Path(self.enterContext(tempfile.TemporaryDirectory()))
        self.path = root / "membership.sqlite3"
        self.owner_token = secrets.token_urlsafe(32)
        self.space = Workspace(self.path, "team", owner=self.owner_token, enabled=True)
        self.clock = self.enterContext(patch("packages.foundation.workspace.time.time", return_value=1000))

    def admin(self, op, **data):
        return self.space.call(op, self.owner_token, data)

    def member(self, role="member", **data):
        invite = self.admin("invite", role=role, **data)
        return self.space.call("join", invite["invitation"], {})

    def put(self, token, key):
        return self.space.call("put", token, dict(
            id=key, title="synthetic-title", body="synthetic-private-body", base=0, request=key,
        ))

    def event(self, action, result, actor, target, at=1000):
        expected = dict(actor=actor, action=action, target=target, at=at, result=result)
        self.assertTrue(any(
            {key: value for key, value in event.items() if key != "seq"} == expected
            for event in self.admin("audit")["events"]
        ), expected)

    def test_invitation_listing_withdrawal_and_replay(self):
        first = self.admin("invite", role="member")
        short = self.admin("invite", role="guest", seconds=10)
        self.assertEqual(self.admin("invitations")["items"], [
            dict(id=short["id"], role="guest", expires=1010),
            dict(id=first["id"], role="member", expires=87400),
        ])
        self.assertNotEqual(first["id"], fingerprint(first["invitation"]))
        member = self.member()
        with self.assertRaisesRegex(Problem, "owner_only"):
            self.space.call("invitations", member["token"], {})
        with self.assertRaisesRegex(Problem, "not_found"):
            self.admin("withdraw", id=first["invitation"])
        self.admin("withdraw", id=first["id"])
        with self.assertRaisesRegex(Problem, "not_found"):
            self.admin("withdraw", id=first["id"])
        with self.assertRaisesRegex(Problem, "invalid_invitation"):
            self.space.call("join", first["invitation"], {})
        self.event("invite", "success", "owner", first["id"])
        self.event("withdraw", "success", "owner", first["id"])
        self.event("withdraw", "failed", "owner", first["id"])
        self.event("join", "denied", "", first["id"])
        self.event("invitations", "denied", member["id"], "")
        self.clock.return_value = 1010
        self.assertEqual(self.admin("invitations"), {"items": []})
        with self.assertRaisesRegex(Problem, "invalid_invitation"):
            self.space.call("join", short["invitation"], {})
        self.event("join", "denied", "", short["id"], at=1010)

    def test_guest_expires_at_boundary_and_cannot_be_recovered(self):
        guest = self.member("guest", seconds=10)
        self.put(self.owner_token, "assigned")
        self.put(self.owner_token, "team")
        self.admin("share", id="assigned", rev=1, scope="member", member=guest["id"])
        self.admin("share", id="team", rev=1, scope="team")
        self.clock.return_value = 1009
        self.assertEqual([row["id"] for row in self.space.call("search", guest["token"], {})["items"]], ["assigned"])
        with self.assertRaisesRegex(Problem, "read_only"):
            self.space.call("pair", guest["token"], {})
        self.clock.return_value = 1010
        row = next(row for row in self.admin("members")["items"] if row["id"] == guest["id"])
        self.assertEqual((row["expires"], row["active"]), (1010, 0))
        with self.assertRaisesRegex(Problem, "access_denied"):
            self.space.call("read", guest["token"], {"id": "assigned"})
        self.event("guest_expired", "denied", guest["id"], guest["id"], at=1010)
        self.admin("revoke", id=guest["id"])
        with self.assertRaisesRegex(Problem, "not_recoverable"):
            self.admin("recover_member", id=guest["id"])

    def test_guest_expiry_backfill_on_reopen_and_first_request(self):
        offline, requested, audited, revoked = [self.member("guest", seconds=ttl) for ttl in (10, 20, 30, 30)]
        self.admin("revoke", id=revoked["id"])
        self.assertFalse(any(row["action"] == "guest_expired" for row in self.admin("audit")["events"]))

        self.clock.return_value = 1015
        self.space = Workspace(self.path, "team")

        def expirations():
            with closing(sqlite3.connect(self.path)) as db:
                return db.execute("SELECT actor,target,at,result FROM audit WHERE action='guest_expired' ORDER BY seq").fetchall()

        self.assertEqual(expirations(), [(offline["id"], offline["id"], 1010, "denied")])
        self.clock.return_value = 1025

        def denied(_):
            with self.assertRaisesRegex(Problem, "access_denied"):
                self.space.call("read", requested["token"], {"id": "synthetic-doc"})

        with ThreadPoolExecutor(max_workers=2) as pool:
            list(pool.map(denied, range(2)))
        self.assertEqual(len(expirations()), 2)
        self.clock.return_value = 1040
        self.event("guest_expired", "denied", audited["id"], audited["id"], at=1030)
        self.space = Workspace(self.path, "team")
        denied(None)
        self.assertEqual(expirations(), [(guest["id"], guest["id"], at, "denied")
                                        for guest, at in ((offline, 1010), (requested, 1020), (audited, 1030))])
        self.event("revoke", "success", "owner", revoked["id"])

    def test_guest_expiry_folds_legacy_denials_without_rewriting_audit(self):
        guest, revoked_late, revoked_early = [self.member("guest", seconds=10) for _ in range(3)]
        self.admin("revoke", id=revoked_early["id"])
        self.clock.return_value = 1020
        with closing(sqlite3.connect(self.path)) as db, db:
            db.executemany("INSERT INTO audit(actor,action,target,at,result) VALUES(?,'guest_expired',?,?,'denied')",
                           [(guest["id"], guest["id"], 1012 + offset % 7) for offset in range(205)])
            db.execute("UPDATE members SET active=0 WHERE id=?", (revoked_late["id"],))
            db.execute("INSERT INTO audit(actor,action,target,at) VALUES('owner','revoke',?,1015)", (revoked_late["id"],))
            db.executemany("INSERT INTO audit(actor,action,target,at,result) VALUES('owner','guest_expired',?,?,'denied')",
                           [(revoked_late["id"], at) for at in (1011, 1012)])
            originals = db.execute("SELECT * FROM audit ORDER BY seq").fetchall()

        for _ in range(2):
            self.space = Workspace(self.path, "team")
            events = self.admin("audit")["events"]
            rows = [row for row in events if row["action"] == "guest_expired"]
            self.assertCountEqual(
                [(row["actor"], row["target"], row["at"], row["result"]) for row in rows],
                [(item["id"], item["id"], 1010, "denied") for item in (guest, revoked_late)]
                + [("owner", revoked_late["id"], at, "denied") for at in (1011, 1012)],
            )
            self.assertIn(originals[0][0], {row["seq"] for row in events})
            with closing(sqlite3.connect(self.path)) as db:
                raw = db.execute("SELECT * FROM audit ORDER BY seq").fetchall()
            self.assertEqual(raw[:len(originals)], originals)
            self.assertEqual(len(raw), len(originals) + 1)

    def test_denied_operations_audit_only_verified_targets(self):
        member, guest = self.member(), self.member("guest")
        pair = self.space.call("pair", member["token"], {})
        device = self.space.call("redeem", pair["pairing"], {"label": "synthetic-label"})
        invite = self.admin("invite", role="member")
        for op, actor, token, target, reason in (
            ("withdraw", member["id"], member["token"], invite["id"], "owner_only"),
            ("revoke", member["id"], device["token"], guest["id"], "primary_only"),
            ("recover_member", guest["id"], guest["token"], member["id"], "owner_only"),
            ("unpair", guest["id"], guest["token"], device["id"], "read_only"),
            ("rotate", member["id"], device["token"], member["id"], "primary_only"),
        ):
            with self.subTest(operation=op):
                with self.assertRaisesRegex(Problem, reason):
                    self.space.call(op, token, {"id": target})
                self.event(op, "denied", actor, target)
        private_input = "synthetic-unknown-sensitive-input"
        for target in (private_input, invite["invitation"], fingerprint(invite["invitation"])):
            with self.assertRaisesRegex(Problem, "owner_only"):
                self.space.call("withdraw", member["token"], {"id": target})
            self.event("withdraw", "denied", member["id"], "")
        self.assertTrue(self.space.call("capabilities", device["token"], {})["paired"])
        self.assertEqual(self.space.call("capabilities", guest["token"], {})["role"], "guest")
        self.assertIn(invite["id"], {row["id"] for row in self.admin("invitations")["items"]})
        log = json.dumps(self.admin("audit"))
        for value in (private_input, invite["invitation"], fingerprint(invite["invitation"])):
            self.assertNotIn(value, log)

    def test_unpair_and_rotate_keep_account_identity(self):
        member = self.member()
        token, member_id = member["token"], member["id"]

        def call(op, **data):
            return self.space.call(op, token, data)

        first = self.space.call("redeem", call("pair")["pairing"], {"label": "synthetic-label"})
        other = self.space.call("redeem", call("pair")["pairing"], {"label": "other-device"})
        pending = call("pair")
        with self.assertRaisesRegex(Problem, "unknown_device"):
            self.admin("unpair", id=other["id"])
        call("unpair", id=first["id"])
        with self.assertRaisesRegex(Problem, "access_denied"):
            self.space.call("capabilities", first["token"], {})
        self.assertEqual(call("capabilities")["member"], member_id)
        self.assertTrue(self.space.call("capabilities", other["token"], {})["paired"])
        next_token = secrets.token_urlsafe(32)
        with self.assertRaisesRegex(Problem, "primary_only"):
            self.space.call("rotate", other["token"], {"next": next_token})
        call("rotate", next=next_token)
        for old in (token, other["token"]):
            with self.assertRaisesRegex(Problem, "access_denied"):
                self.space.call("capabilities", old, {})
        with self.assertRaisesRegex(Problem, "invalid_pairing"):
            self.space.call("redeem", pending["pairing"], {"label": "stale"})
        with self.assertRaisesRegex(Problem, "invalid_credential"):
            self.space.call("rotate", next_token, {"next": token})
        self.assertEqual(self.space.call("capabilities", next_token, {})["member"], member_id)
        self.event("unpair", "success", member_id, first["id"])
        self.event("paired", "success", member_id, other["id"])
        self.event("rotate", "success", member_id, member_id)
        self.event("rotate", "failed", member_id, member_id)
        self.event("redeem", "denied", "", "")

    def test_recovery_requires_both_credentials_and_restores_same_private_space(self):
        member, peer = self.member(), self.member()
        old, member_id = member["token"], member["id"]
        current = secrets.token_urlsafe(32)
        self.space.call("rotate", old, {"next": current})
        for key in ("private", "outgoing"):
            self.put(current, key)
        self.space.call("share", current, dict(id="outgoing", rev=1, scope="team"))
        self.put(self.owner_token, "incoming")
        self.admin("share", id="incoming", rev=1, scope="member", member=member_id)
        self.put(self.owner_token, "current-team")
        self.admin("share", id="current-team", rev=1, scope="team")
        pair = self.space.call("pair", current, {})
        device = self.space.call("redeem", pair["pairing"], {"label": "synthetic-label"})
        pending = self.space.call("pair", current, {})
        job = self.space.call("submit", current, dict(video="abcdefghijk", request="synthetic-job"))
        with self.assertRaisesRegex(Problem, "not_recoverable"):
            self.admin("recover_member", id=member_id)
        self.admin("revoke", id=member_id)
        self.space = Workspace(self.path, "team", enabled=True)
        for token in (old, current, device["token"]):
            with self.assertRaisesRegex(Problem, "access_denied"):
                self.space.call("pull", token, {})
        with self.assertRaisesRegex(Problem, "invalid_pairing"):
            self.space.call("redeem", pending["pairing"], {"label": "stale"})
        for key in ("private", "outgoing"):
            with self.assertRaisesRegex(Problem, "not_found"):
                self.admin("read", id=key)

        withdrawn = self.admin("recover_member", id=member_id)
        self.admin("withdraw", id=withdrawn["id"])
        superseded = self.admin("recover_member", id=member_id)
        expiring = self.admin("recover_member", id=member_id)
        self.clock.return_value = 1300
        self.assertEqual(self.admin("invitations"), {"items": []})
        for ticket in (withdrawn, superseded, expiring):
            with self.assertRaisesRegex(Problem, "invalid_recovery"):
                self.space.call("recover_join", current, {"invitation": ticket["invitation"]})

        ticket = self.admin("recover_member", id=member_id)
        body = {"invitation": ticket["invitation"]}
        self.assertEqual(self.admin("invitations")["items"], [
            dict(id=ticket["id"], role="member", expires=1600, recovery_member=member_id),
        ])
        with self.assertRaisesRegex(Problem, "invalid_invitation"):
            self.space.call("join", ticket["invitation"], {})
        for token in (self.owner_token, peer["token"], device["token"], ticket["invitation"], old):
            with self.assertRaisesRegex(Problem, "invalid_recovery"):
                self.space.call("recover_join", token, body)
        ordinary = self.admin("invite", role="member")
        with self.assertRaisesRegex(Problem, "invalid_recovery"):
            self.space.call("recover_join", current, {"invitation": ordinary["invitation"]})

        def exchange(_):
            try:
                return self.space.call("recover_join", current, body)
            except Problem as exc:
                self.assertEqual(exc.reason, "invalid_recovery")
                return None

        with ThreadPoolExecutor(max_workers=2) as pool:
            outcomes = list(pool.map(exchange, range(2)))
        self.assertEqual(sum(outcome is not None for outcome in outcomes), 1)
        restored = next(outcome for outcome in outcomes if outcome is not None)
        self.assertEqual(restored["id"], member_id)
        self.assertEqual(self.space.call("capabilities", restored["token"], {})["role"], "member")
        self.assertEqual(self.space.call("devices", restored["token"], {}), {"items": [], "requests": []})
        self.assertEqual(self.space.call("status", restored["token"], {"id": job["id"]})["state"], "cancelled")
        self.assertEqual(
            {item["id"] for item in self.space.call("pull", restored["token"], {})["items"]},
            {"private", "outgoing", "current-team"},
        )
        self.assertEqual(self.space.call("read", restored["token"], {"id": "private"})["body"], "synthetic-private-body")
        with self.assertRaisesRegex(Problem, "not_found"):
            self.admin("read", id="outgoing")
        with self.assertRaisesRegex(Problem, "access_denied"):
            self.space.call("capabilities", current, {})
        with self.assertRaisesRegex(Problem, "invalid_credential"):
            self.space.call("rotate", restored["token"], {"next": current})
        self.event("revoke", "success", "owner", member_id)
        self.event("recover_join", "denied", "owner", ticket["id"], at=1300)
        self.event("recover_join", "success", member_id, ticket["id"], at=1300)
        self.event("recover_join", "denied", "", ticket["id"], at=1300)
        events = self.admin("audit")["events"]
        issued = next(event for event in events if event.get("invitation_id") == withdrawn["id"])
        withdrawal = next(event for event in events if event["action"] == "withdraw" and event["target"] == withdrawn["id"])
        self.assertEqual((issued["actor"], issued["action"], issued["target"], issued["result"]),
                         ("owner", "recover_member", member_id, "success"))
        self.assertGreater(withdrawal["seq"], issued["seq"])
        self.assertEqual([event["seq"] for event in events], sorted({event["seq"] for event in events}, reverse=True))
        log = json.dumps(events)
        for secret in (old, current, restored["token"], self.owner_token, device["token"], ticket["invitation"],
                       pending["pairing"], "synthetic-label", "synthetic-title", "synthetic-private-body"):
            self.assertNotIn(secret, log)
            self.assertNotIn(fingerprint(secret), log)

    def test_failed_redeem_rolls_back_without_losing_audit(self):
        pair = self.admin("pair")
        with self.assertRaisesRegex(Problem, "invalid_request"):
            self.space.call("redeem", pair["pairing"], {"label": []})
        self.event("redeem", "failed", "owner", pair["id"])
        self.assertEqual(self.admin("devices"), {"items": [], "requests": []})
        device = self.space.call("redeem", pair["pairing"], {"label": "synthetic-label"})
        self.event("paired", "success", "owner", device["id"])
        with self.assertRaisesRegex(Problem, "invalid_pairing"):
            self.space.call("redeem", pair["pairing"], {"label": "synthetic-label"})

    def test_removed_device_and_pairing_credentials_stay_retired_after_reopen(self):
        member = self.member()
        token = member["token"]
        retired = []
        for operation in ("unpair", "rotate", "revoke"):
            consumed = self.space.call("pair", token, {})
            device = self.space.call("redeem", consumed["pairing"], {"label": "synthetic-device"})
            pending = self.space.call("pair", token, {})
            if operation == "unpair":
                for item in (device, pending):
                    self.space.call("unpair", token, {"id": item["id"]})
            elif operation == "rotate":
                replacement = secrets.token_urlsafe(32)
                self.space.call("rotate", token, {"next": replacement})
                token = replacement
            else:
                self.admin("revoke", id=member["id"])
            retired.extend((consumed["pairing"], device["token"], pending["pairing"]))

        self.space = Workspace(self.path, "team")
        with closing(sqlite3.connect(self.path)) as db:
            registered = {row[0] for row in db.execute("SELECT token FROM retired_tokens")}
        self.assertEqual(len(registered), len(retired) + 2)
        self.assertTrue({fingerprint(old) for old in retired} <= registered)
        ticket = self.admin("recover_member", id=member["id"])
        peer = self.member()
        for index, old in enumerate(retired):
            with self.subTest(credential=index):
                with self.assertRaisesRegex(Problem, "invalid_credential"):
                    self.space.call("rotate", peer["token"], {"next": old})
                with self.assertRaisesRegex(Problem, "invalid_credential"):
                    self.space.call("recover_join", token, {"invitation": ticket["invitation"], "next": old})
        recovered = self.space.call("recover_join", token, {"invitation": ticket["invitation"]})
        self.assertEqual(recovered["id"], member["id"])
        self.assertEqual(self.space.call("devices", recovered["token"], {}), {"items": [], "requests": []})
        self.assertEqual(self.space.call("capabilities", peer["token"], {})["member"], peer["id"])

    def test_new_pairing_retires_pending_codes_for_only_that_account(self):
        member = self.member()
        first = self.admin("pair")
        device = self.space.call("redeem", first["pairing"], {"label": "existing-device"})
        old = self.admin("pair")
        other = self.space.call("pair", member["token"], {})
        latest = self.admin("pair")

        self.event("pair_superseded", "success", "owner", old["id"])
        with self.assertRaisesRegex(Problem, "invalid_pairing"):
            self.space.call("redeem", old["pairing"], {"label": "stale"})
        with self.assertRaisesRegex(Problem, "invalid_credential"):
            self.space.call("rotate", member["token"], {"next": old["pairing"]})
        self.space.call("redeem", latest["pairing"], {"label": "new-device"})
        self.space.call("redeem", other["pairing"], {"label": "other-account"})
        self.assertEqual(self.space.call("capabilities", device["token"], {})["member"], "owner")
        log = json.dumps(self.admin("audit"))
        self.assertNotIn(old["pairing"], log)
        self.assertNotIn(fingerprint(old["pairing"]), log)

    def test_concurrent_pairing_issuance_keeps_last_committed_code(self):
        with ThreadPoolExecutor(max_workers=4) as pool:
            issued = {item["id"]: item for item in pool.map(lambda _: self.admin("pair"), range(4))}
        events = self.admin("audit")["events"]
        latest = next(event["target"] for event in events if event["action"] == "pair")
        self.assertCountEqual([event["target"] for event in events if event["action"] == "pair_superseded"],
                              issued.keys() - {latest})
        for key in issued.keys() - {latest}:
            with self.assertRaisesRegex(Problem, "invalid_pairing"):
                self.space.call("redeem", issued[key]["pairing"], {"label": "stale"})
        self.space.call("redeem", issued[latest]["pairing"], {"label": "latest"})

    def test_legacy_pairing_migration_keeps_newest_and_existing_device(self):
        member = self.member()
        old, latest, device = (secrets.token_urlsafe(32) for _ in range(3))
        with closing(sqlite3.connect(self.path)) as db, db:
            db.execute("DROP TABLE pairing")
            db.execute("DROP TABLE devices")
            db.execute("DROP TABLE retired_tokens")
            db.execute("CREATE TABLE pairing(id TEXT PRIMARY KEY,secret TEXT UNIQUE,member TEXT,expires INTEGER)")
            db.execute("""
                CREATE TABLE devices(id TEXT PRIMARY KEY,secret TEXT UNIQUE,member TEXT,label TEXT,expires INTEGER)
            """)
            db.executemany("INSERT INTO pairing VALUES(?,?,'owner',1300)", [
                ("legacy-first", fingerprint(old)), ("legacy-last", fingerprint(latest)),
            ])
            db.execute("INSERT INTO devices VALUES('legacy-device',?,'owner','synthetic',2000)",
                       (fingerprint(device),))
        for _ in range(2):
            self.space = Workspace(self.path, "team")
        audit = self.admin("audit")["events"]
        self.assertEqual([row["target"] for row in audit if row["action"] == "pair_superseded"], ["legacy-first"])
        self.assertEqual(self.space.call("capabilities", device, {})["member"], "owner")
        with self.assertRaisesRegex(Problem, "invalid_pairing"):
            self.space.call("redeem", old, {"label": "legacy-stale"})
        with self.assertRaisesRegex(Problem, "invalid_credential"):
            self.space.call("rotate", member["token"], {"next": old})
        self.space.call("redeem", latest, {"label": "legacy-latest"})

    def test_credential_collision_rolls_back_pairing_state_and_audit(self):
        pair = self.admin("pair")
        with patch("packages.foundation.devices.secrets.token_urlsafe", return_value=pair["pairing"]):
            with self.assertRaisesRegex(Problem, "invalid_credential"):
                self.admin("pair")
            with self.assertRaisesRegex(Problem, "invalid_credential"):
                self.space.call("redeem", pair["pairing"], {"label": "collision"})
        self.assertFalse(any(row["action"] == "pair_superseded" for row in self.admin("audit")["events"]))
        self.event("pair", "failed", "owner", "")
        self.event("redeem", "failed", "owner", pair["id"])
        self.space.call("redeem", pair["pairing"], {"label": "valid"})

        latest = self.admin("pair")
        with patch("packages.foundation.devices.secrets.token_urlsafe", return_value=pair["pairing"]):
            with self.assertRaisesRegex(Problem, "invalid_credential"):
                self.admin("pair")
            with self.assertRaisesRegex(Problem, "invalid_credential"):
                self.space.call("redeem", latest["pairing"], {"label": "retired-collision"})
        self.space.call("redeem", latest["pairing"], {"label": "valid"})

    def test_failed_issuance_rolls_back_supersession_and_retirement(self):
        pair = self.admin("pair")

        def fail_after_supersession(db, actor, action, target):
            if action == "pair":
                raise Problem(500, "synthetic_failure")
            emit(db, actor, action, target)

        with patch("packages.foundation.devices.emit", side_effect=fail_after_supersession):
            with self.assertRaisesRegex(Problem, "synthetic_failure"):
                self.admin("pair")
        self.assertFalse(any(row["action"] == "pair_superseded" for row in self.admin("audit")["events"]))
        with closing(sqlite3.connect(self.path)) as db:
            self.assertIsNone(db.execute("SELECT 1 FROM retired_tokens WHERE token=?",
                                         (fingerprint(pair["pairing"]),)).fetchone())
        self.space.call("redeem", pair["pairing"], {"label": "still-valid"})

    def test_v1_recovery_routes_and_authorization(self):
        def post(op, token, data, *, lose_reply=False):
            raw = json.dumps(data).encode()
            handler = Mock(
                path="/v1/" + op, rfile=BytesIO(raw), wfile=BytesIO(),
                **{"server.space": self.space},
            )
            if lose_reply:
                handler.wfile = Mock()
                handler.wfile.write.side_effect = BrokenPipeError
            handler.headers.get.side_effect = {
                "Authorization": "Bearer " + token, "Content-Length": str(len(raw)),
            }.get
            handler.headers.get_content_type.return_value = "application/json"
            handler.headers.__contains__ = Mock(return_value=False)
            Handler.do_POST(handler)
            handler.send_header.assert_any_call("Cache-Control", "no-store")
            return handler.send_response.call_args.args[0], json.loads(handler.wfile.getvalue())

        member = self.member()
        self.admin("revoke", id=member["id"])
        status, ticket = post("recover_member", self.owner_token, {"id": member["id"]})
        self.assertEqual(status, 200)
        status, listing = post("invitations", self.owner_token, {})
        self.assertEqual((status, listing), (200, {"items": [
            dict(id=ticket["id"], role="member", expires=1300, recovery_member=member["id"]),
        ]}))
        next_token = secrets.token_urlsafe(32)
        body = {"invitation": ticket["invitation"], "next": next_token}
        self.assertEqual(post("recover_join", self.owner_token, body), (403, {"error": "invalid_recovery"}))
        self.assertEqual(post("recover_join", member["token"], {**body, "id": member["id"]}),
                         (400, {"error": "invalid_request"}))
        self.assertEqual(post("capabilities", next_token, {}), (403, {"error": "access_denied"}))
        with self.assertRaises(BrokenPipeError):
            post("recover_join", member["token"], body, lose_reply=True)
        self.space = Workspace(self.path, "team")
        status, result = post("capabilities", next_token, {})
        self.assertEqual((status, result["member"], result["role"]), (200, member["id"], "member"))
        self.assertEqual(post("capabilities", member["token"], {}), (403, {"error": "access_denied"}))
        self.assertEqual(post("recover_join", member["token"], body), (403, {"error": "invalid_recovery"}))
        status, audit = post("audit", self.owner_token, {})
        self.assertEqual(status, 200)
        self.assertEqual(set(audit["events"][0]), {"seq", "actor", "action", "target", "at", "result"})
        self.assertNotIn(next_token, json.dumps(audit))
        self.assertNotIn(fingerprint(next_token), json.dumps(audit))

    def test_recovery_rejects_invalid_or_reused_next_without_consuming_ticket(self):
        member, other = self.member(), self.member()
        previous = member["token"]
        current, replacement = secrets.token_urlsafe(32), secrets.token_urlsafe(32)
        self.space.call("rotate", previous, {"next": current})
        self.admin("revoke", id=member["id"])
        ticket = self.admin("recover_member", id=member["id"])
        for rejected, expected in (
            (None, "invalid_request"), ("too-short", "invalid_request"),
            (current, "invalid_credential"), (previous, "invalid_credential"),
            (other["token"], "invalid_credential"), (ticket["invitation"], "invalid_credential"),
        ):
            with self.subTest(reason=expected):
                with self.assertRaisesRegex(Problem, expected):
                    self.space.call("recover_join", current, {"invitation": ticket["invitation"], "next": rejected})
        self.assertEqual(self.admin("invitations")["items"], [
            dict(id=ticket["id"], role="member", expires=1300, recovery_member=member["id"]),
        ])
        self.event("recover_join", "failed", member["id"], ticket["id"])
        result = self.space.call("recover_join", current, {"invitation": ticket["invitation"], "next": replacement})
        self.assertEqual(result, {"id": member["id"], "token": replacement})

    def test_legacy_database_migration_and_withdrawal_handle(self):
        old_invite, old_token = secrets.token_urlsafe(32), secrets.token_urlsafe(32)
        with closing(sqlite3.connect(self.path)) as db, db:
            db.executescript("""
                DROP TABLE audit;
                DROP TABLE invites;
                CREATE TABLE audit(seq INTEGER PRIMARY KEY,actor TEXT,action TEXT,target TEXT,at INTEGER);
                CREATE TABLE invites(secret TEXT PRIMARY KEY,role TEXT,expires INTEGER);
                INSERT INTO audit VALUES (1,'owner','failed','job-id',800);
                INSERT INTO audit VALUES (2,'owner','invite','guest',801);
                INSERT INTO members VALUES ('legacy-member','member','',0,0);
                INSERT INTO docs VALUES ('legacy-doc','legacy-member','title','body',1,1);
            """)
            db.execute("INSERT INTO audit VALUES (3,'owner','withdraw',?,802)", (fingerprint(old_invite),))
            db.execute("INSERT INTO invites VALUES (?,'guest',2000)", (fingerprint(old_invite),))
            db.execute("UPDATE members SET token=? WHERE id='legacy-member'", (fingerprint(old_token),))
            originals = db.execute("SELECT * FROM audit ORDER BY seq").fetchall()
        self.space = Workspace(self.path, "team")
        legacy_id = self.admin("invitations")["items"][0]["id"]
        self.assertNotEqual(legacy_id, fingerprint(old_invite))
        self.space = Workspace(self.path, "team")
        self.assertEqual(self.admin("invitations")["items"][0]["id"], legacy_id)
        self.admin("withdraw", id=fingerprint(old_invite))
        with self.assertRaisesRegex(Problem, "invalid_invitation"):
            self.space.call("join", old_invite, {})
        self.event("withdraw", "success", "owner", "", at=802)
        self.event("withdraw", "success", "owner", legacy_id)
        self.event("invite", "success", "owner", "guest", at=801)
        self.event("failed", "failed", "owner", "job-id", at=800)
        self.assertNotIn(fingerprint(old_invite), json.dumps(self.admin("audit")))
        with closing(sqlite3.connect(self.path)) as db:
            raw = db.execute("SELECT seq,actor,action,target,at FROM audit WHERE seq<=3 ORDER BY seq").fetchall()
        self.assertEqual(raw, originals)
        ticket = self.admin("recover_member", id="legacy-member")
        recovered = self.space.call("recover_join", old_token, {"invitation": ticket["invitation"]})
        self.assertEqual(recovered["id"], "legacy-member")
        self.assertEqual(self.space.call("read", recovered["token"], {"id": "legacy-doc"})["body"], "body")
        with self.assertRaisesRegex(Problem, "not_found"):
            self.admin("read", id="legacy-doc")

    def test_audit_pages_use_exclusive_sequence_after_legacy_projection(self):
        guest = self.member("guest", seconds=10)
        member = self.member()
        device = self.space.call("redeem", self.admin("pair")["pairing"], {"label": "synthetic"})
        self.clock.return_value = 1010
        self.admin("members")
        legacy_handle = fingerprint("synthetic-legacy-withdrawal")
        with self.space.transaction() as db:
            first_expiry = db.execute("SELECT seq FROM audit WHERE action='guest_expired'").fetchone()[0]
            db.executemany("INSERT INTO audit(actor,action,target,at) VALUES('owner','withdraw',?,1010)",
                           [(legacy_handle,)] * 405)
            db.executemany("INSERT INTO audit(actor,action,target,at) VALUES(?,'guest_expired',?,1011)",
                           [(guest["id"], guest["id"])] * 207)
            expected = [row[0] for row in db.execute(
                "SELECT seq FROM audit WHERE action!='guest_expired' OR seq=? ORDER BY seq DESC",
                (first_expiry,),
            )]
        first = self.admin("audit")
        self.assertEqual(len(first["events"]), 200)
        self.assertEqual(first["next"], first["events"][-1]["seq"])
        self.assertEqual([row["seq"] for row in first["events"]], expected[:200])
        for bad in (None, True, 1.5, "1", {}, [], 0, -1, 1 << 63):
            with self.subTest(cursor=bad), self.assertRaisesRegex(Problem, "invalid_request"):
                self.admin("audit", before=bad)
        for token, reason in ((member["token"], "owner_only"), (device["token"], "primary_only"),
                              (guest["token"], "access_denied")):
            with self.assertRaisesRegex(Problem, reason):
                self.space.call("audit", token, {"before": first["next"]})
        second = self.admin("audit", before=first["next"])
        self.assertEqual(len(second["events"]), 200)
        self.assertEqual(second["next"], second["events"][-1]["seq"])
        last = self.admin("audit", before=second["next"])
        self.assertIsNone(last["next"])
        events = first["events"] + second["events"] + last["events"]
        self.assertEqual([row["seq"] for row in events], expected)
        self.assertNotIn(legacy_handle, json.dumps(events))
        self.assertEqual(self.admin("audit", before=1), {"events": [], "next": None})

