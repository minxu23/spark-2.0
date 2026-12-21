"""Stage 16 server-side recovery contracts for paired Team and Cloud devices."""

import base64
import hashlib
import secrets
import tempfile
import unittest
from pathlib import Path
from types import SimpleNamespace
from unittest.mock import patch

from packages.foundation import workspace


DOC = "stage16-synthetic"
TARGET = {"kind": "doc", "id": DOC}
BODY = "合成正文第一段。\n\n合成正文第二段。"
MARKS = [{"section": "body", "paragraph": 0, "note": "合成批注"}]


class Stage16Recovery(unittest.TestCase):
    def setUp(self):
        self.enterContext(patch.object(workspace, "time", SimpleNamespace(time=lambda: self.now)))
        self.scratch = Path(self.enterContext(tempfile.TemporaryDirectory(prefix="spark-stage16-")))

    def open_workspace(self, mode, *, enabled=False):
        self.now = 1_800_000_000
        self.owner = secrets.token_urlsafe(32)
        self.space = workspace.Workspace(self.scratch / f"{mode}.sqlite", mode,
                                         owner=self.owner, enabled=enabled)

    def call(self, operation, token, **payload):
        return self.space.call(operation, token, payload)

    def assert_denied(self, code, reason, operation, token, **payload):
        with self.assertRaises(workspace.Problem, msg=operation) as failure:
            self.call(operation, token, **payload)
        self.assertEqual((failure.exception.code, failure.exception.reason), (code, reason), operation)

    def join(self):
        invite = self.call("invite", self.owner, role="member")
        return self.call("join", invite["invitation"])

    def pair(self, primary, label):
        ticket = self.call("pair", primary)
        device = self.call("redeem", ticket["pairing"], label=label)
        self.assertNotEqual(device["token"], primary)
        self.assert_denied(403, "invalid_pairing", "redeem", ticket["pairing"], label=label)
        return device

    def assert_hidden(self, token):
        self.assert_denied(404, "not_found", "reader", token, **TARGET)
        self.assert_denied(404, "not_found", "read", token, id=DOC)
        self.assertEqual(self.call("versions", token, ids=[DOC]), {})
        for operation in ("shelf", "pull", "search"):
            self.assertNotIn(DOC, [row["id"] for row in self.call(operation, token)["items"]], operation)

    def test_offline_conflicts_replay_and_share_revocation(self):
        for mode in ("team", "cloud"):
            with self.subTest(mode=mode):
                self.open_workspace(mode)
                self.check_recovery(mode)

    def check_recovery(self, mode):
        author = self.join()
        primary = author["token"]
        phone = self.pair(primary, "Synthetic phone")["token"]
        tablet = self.pair(primary, "Synthetic tablet")["token"]
        recipient = self.join()
        old_reader = self.pair(recipient["token"], "Synthetic reader")["token"]
        next_reader = self.join()

        raw = b"synthetic attachment"
        attachment = dict(name="fixture.txt", data=base64.b64encode(raw).decode("ascii"),
                          sha256=hashlib.sha256(raw).hexdigest())
        initial = dict(id=DOC, base=0, title="合成资料", body=BODY, request="create",
                       attachments=[attachment])
        created = self.call("put", primary, **initial)
        grant = self.call("share", primary, id=DOC, rev=created["rev"],
                          scope="member", member=recipient["id"], seconds=600)
        rev = grant["rev"]
        self.assertEqual(self.call("read", old_reader, id=DOC)["body"], BODY)
        self.assertEqual(self.call("versions", old_reader, ids=[DOC]), {DOC: rev})
        self.assert_hidden(next_reader["token"])
        self.assert_denied(403, "primary_only", "share", phone, id=DOC, rev=rev, scope="private")

        opened = self.call("reader", phone, **TARGET)
        reading = dict(**TARGET, rev=rev, version=opened["version"], section="body",
                       paragraph=0, marks=MARKS)
        saved = self.call("reading_save", phone, **reading)
        before_scroll = self.call("reader", tablet, **TARGET)
        self.assertEqual((before_scroll["version"], before_scroll["marks"]), (saved["version"], MARKS))
        self.assertEqual(self.call("reader", old_reader, **TARGET)["marks"], [])

        # The offline phone keeps the last confirmed state while the tablet scrolls.
        queued_read = dict(reading, version=saved["version"],
                           marks=[dict(MARKS[0], note="离线批注")])
        scrolled = self.call("reading_save", tablet,
                             **dict(reading, version=saved["version"], paragraph=1))
        self.assert_denied(409, "revision_conflict", "reading_save", phone, **queued_read)
        fresh = self.call("reader", phone, **TARGET)
        self.assertEqual((fresh["version"], fresh["paragraph"], fresh["marks"]),
                         (scrolled["version"], 1, MARKS))
        shelf_item, = self.call("shelf", phone)["items"]
        self.assertEqual((shelf_item["rev"], shelf_item["updated"]), (rev, self.now))
        merged = dict(queued_read, version=fresh["version"], paragraph=fresh["paragraph"])
        self.now += 1
        confirmed = self.call("reading_save", phone, **merged)
        self.assertEqual(self.call("reader", tablet, **TARGET)["marks"], queued_read["marks"])
        self.assertEqual(self.call("shelf", tablet)["items"], [shelf_item])

        queued_put = dict(id=DOC, base=rev, title=initial["title"], body=BODY + "\n\n离线补记。",
                          request="offline")
        online_put = dict(queued_put, body=BODY + "\n\n在线补记。", request="online")
        online = self.call("put", tablet, **online_put)
        self.assert_denied(409, "revision_conflict", "put", phone, **queued_put)
        self.assert_denied(409, "revision_conflict", "reading_save", phone,
                           **dict(merged, version=confirmed["version"]))
        current = self.call("read", phone, id=DOC)
        self.assertEqual((current["rev"], current["body"], current["attachments"]),
                         (online["rev"], online_put["body"], [attachment]))
        self.assert_hidden(old_reader)
        self.assert_denied(404, "not_found", "reading_save", old_reader, **reading)

        # Reconcile against the online revision, retaining both edits.
        recovered = self.call("put", phone, **dict(queued_put, base=current["rev"],
                              body=current["body"] + "\n\n离线补记。", request="reconciled"))
        self.assertEqual(self.call("put", primary, **online_put), online)
        self.assert_denied(409, "request_changed", "put", phone,
                           **dict(online_put, base=recovered["rev"]))
        latest = self.call("read", tablet, id=DOC)
        self.assertEqual((latest["rev"], latest["body"], latest["attachments"]),
                         (recovered["rev"], BODY + "\n\n在线补记。\n\n离线补记。", [attachment]))
        self.assert_denied(403, "not_owner", "put", old_reader, **online_put)
        cleared = self.call("put", phone, **dict(queued_put, base=latest["rev"], body=latest["body"],
                                               request="clear-attachments", attachments=[]))
        self.assertEqual(self.call("read", tablet, id=DOC)["attachments"], [])

        grant = self.call("share", primary, id=DOC, rev=cleared["rev"], scope="member",
                          members=[next_reader["id"]])
        self.assert_hidden(old_reader)
        self.assertEqual(self.call("versions", next_reader["token"], ids=[DOC]), {DOC: grant["rev"]})
        self.assertEqual(self.call("reader", next_reader["token"], **TARGET)["body"], latest["body"])
        private = self.call("share", primary, id=DOC, rev=grant["rev"], scope="private")
        self.assert_hidden(next_reader["token"])
        share_team = dict(id=DOC, rev=private["rev"], scope="team")
        latest_rev = private["rev"]
        if mode == "team":
            team_share = self.call("share", primary, **share_team)
            latest_rev = team_share["rev"]
            self.assertEqual(self.call("versions", old_reader, ids=[DOC]), {DOC: latest_rev})
        else:
            self.assert_denied(400, "invalid_request", "share", primary, **share_team)
            self.assert_hidden(old_reader)
        grant = self.call("share", primary, id=DOC, rev=latest_rev, scope="member",
                          member=next_reader["id"])
        self.assert_hidden(old_reader)
        for token in (next_reader["token"], self.owner):
            self.assert_denied(404, "not_found", "archive", token, id=DOC, rev=grant["rev"])
        self.assert_denied(409, "revision_conflict", "archive", tablet, id=DOC, rev=latest_rev)
        archived = self.call("archive", tablet, id=DOC, rev=grant["rev"])
        self.assert_hidden(next_reader["token"])
        for token in (next_reader["token"], self.owner):
            self.assert_denied(404, "not_found", "restore", token, id=DOC, rev=archived["rev"])
        self.assert_denied(409, "revision_conflict", "restore", phone, id=DOC, rev=grant["rev"])
        self.assert_denied(404, "not_found", "reader", phone, **TARGET)
        self.assertEqual(self.call("versions", phone, ids=[DOC]), {})
        fallback = self.call("read", phone, id=DOC)
        self.assertEqual((fallback["archived"], fallback["rev"], fallback["body"]),
                         (True, archived["rev"], latest["body"]))
        trash_row, = self.call("pull", phone)["items"]
        self.assertEqual((trash_row["id"], trash_row["archived"]), (DOC, True))
        restored = self.call("restore", phone, id=DOC, rev=fallback["rev"])
        self.assertEqual(self.call("versions", tablet, ids=[DOC]), {DOC: restored["rev"]})
        self.assertEqual(self.call("reader", phone, **TARGET)["body"], latest["body"])
        self.assert_hidden(next_reader["token"])

    def test_device_expiry_and_unpair_isolate_the_affected_credential(self):
        for mode in ("team", "cloud"):
            with self.subTest(mode=mode):
                self.open_workspace(mode)
                self.check_device_isolation(mode)

    def check_device_isolation(self, mode):
        member = self.join()
        primary = member["token"]
        first = self.pair(primary, "Synthetic offline phone")
        self.now += 60
        survivor = self.pair(primary, "Synthetic online tablet")
        removed = self.pair(primary, "Synthetic unpaired device")
        main = self.call("capabilities", primary)
        self.assertTrue(main["workspace"])
        for token, paired in ((primary, False), (first["token"], True), (survivor["token"], True)):
            caps = self.call("capabilities", token)
            self.assertEqual((caps["service"], caps["workspace"], caps["member"], caps["role"], caps["paired"]),
                             (mode, main["workspace"], member["id"], "member", paired))

        draft = dict(id=DOC, base=0, title="合成资料", body=BODY, request="device-create")
        created = self.call("put", primary, **draft)
        queued = dict(draft, base=created["rev"], body="离线修改", request="device-update")
        read_operations = (("reader", TARGET), ("read", {"id": DOC}),
                           ("versions", {"ids": [DOC]}), ("shelf", {}), ("pull", {}), ("search", {}))
        self.assertEqual(self.call("read", removed["token"], id=DOC)["rev"], created["rev"])
        self.assertEqual(self.call("unpair", primary, id=removed["id"]), {"revoked": True})
        for operation, payload in (*read_operations, ("put", queued)):
            self.assert_denied(403, "access_denied", operation, removed["token"], **payload)
        self.assertCountEqual([row["id"] for row in self.call("devices", primary)["items"]],
                              [first["id"], survivor["id"]])

        self.now = first["expires"] - 1
        self.assertEqual(self.call("reader", first["token"], **TARGET)["rev"], created["rev"])
        self.now += 1
        for operation, payload in (*read_operations, ("capabilities", {}), ("put", queued),
                                   ("archive", {"id": DOC, "rev": created["rev"]})):
            self.assert_denied(403, "access_denied", operation, first["token"], **payload)
        archived = self.call("archive", survivor["token"], id=DOC, rev=created["rev"])
        self.assert_denied(403, "access_denied", "restore", first["token"], id=DOC, rev=archived["rev"])
        restored = self.call("restore", survivor["token"], id=DOC, rev=archived["rev"])
        queued["base"] = restored["rev"]
        remaining, = self.call("devices", primary)["items"]
        self.assertEqual(remaining["id"], survivor["id"])
        different_account = self.pair(self.join()["token"], "Synthetic switched account")["token"]
        self.assert_hidden(different_account)
        self.assert_denied(403, "not_owner", "put", different_account, **queued)
        self.assertEqual(self.call("read", primary, id=DOC)["body"], BODY)
        self.assertEqual(self.call("versions", survivor["token"], ids=[DOC]), {DOC: restored["rev"]})
        accepted = self.call("put", survivor["token"], **queued)
        self.assertEqual(self.call("read", primary, id=DOC)["rev"], accepted["rev"])
        self.assertEqual(self.call("read", primary, id=DOC)["body"], queued["body"])

    def test_share_replacement_and_expiry_boundaries(self):
        for mode in ("team", "cloud"):
            with self.subTest(mode=mode):
                self.open_workspace(mode)
                self.check_share_expiry()

    def check_share_expiry(self):
        first, second = self.join(), self.join()
        old_token = self.pair(first["token"], "Previous reader")["token"]
        new_token = self.pair(second["token"], "Current reader")["token"]
        created = self.call("put", self.owner, id=DOC, base=0, title="合成资料",
                            body=BODY, request="expiry-source")
        share = dict(id=DOC, scope="member", member=first["id"])
        original = self.call("share", self.owner, **share, rev=created["rev"], seconds=604800)
        self.assertEqual(self.call("reader", old_token, **TARGET)["rev"], original["rev"])
        self.assert_hidden(new_token)

        replacement = dict(share, rev=original["rev"], member=second["id"])
        for seconds in (0, 604801, True):
            with self.subTest(seconds=seconds):
                self.assert_denied(400, "invalid_request", "share", self.owner,
                                   **replacement, seconds=seconds)
                self.assertEqual(self.call("versions", old_token, ids=[DOC]), {DOC: original["rev"]})
                self.assert_hidden(new_token)

        current = self.call("share", self.owner, **replacement, seconds=1)
        self.assert_denied(409, "revision_conflict", "share", self.owner,
                           **share, rev=original["rev"], seconds=604800)
        self.assert_hidden(old_token)
        opened = self.call("reader", new_token, **TARGET)
        self.assertEqual((opened["rev"], opened["body"]), (current["rev"], BODY))
        self.assertEqual(self.call("read", new_token, id=DOC)["rev"], current["rev"])
        self.assertEqual(self.call("versions", new_token, ids=[DOC]), {DOC: current["rev"]})
        for operation in ("shelf", "pull", "search"):
            self.assertIn(DOC, [row["id"] for row in self.call(operation, new_token)["items"]], operation)
        self.now += 1
        self.assert_hidden(new_token)
        self.assert_denied(404, "not_found", "reading_save", new_token, **TARGET,
                           rev=opened["rev"], version=opened["version"], section="body",
                           paragraph=0, marks=MARKS)
        self.assertEqual(self.call("capabilities", new_token)["member"], second["id"])
        for operation, payload in (("reader", TARGET), ("read", {"id": DOC})):
            item = self.call(operation, self.owner, **payload)
            self.assertEqual((item["rev"], item["body"], item["shared"]),
                             (current["rev"], BODY, False))

    def test_job_routing_and_two_section_reading_state(self):
        for mode in ("team", "cloud"):
            with self.subTest(mode=mode):
                self.open_workspace(mode, enabled=True)
                self.check_job_reading(mode)

    def check_job_reading(self, mode):
        primary = self.join()["token"]
        phone = self.pair(primary, "Synthetic phone")["token"]
        tablet = self.pair(primary, "Synthetic tablet")["token"]
        self.call("put", primary, id=DOC, base=0, title="合成资料", body=BODY, request="doc")
        submitted = self.call("submit", phone, video="Stg16_-Test", request="job")
        key = submitted["id"]
        target = dict(kind="job", id=key)
        self.assertEqual(submitted["execution"]["location"], mode)
        self.assert_denied(404, "not_found", "reader", tablet, **target)
        summary = "合成小结。"
        self.assertTrue(self.space.step(lambda _: dict(transcript=BODY, highlights="合成要点", source="youtube")))
        self.assertTrue(self.space.step(lambda _: dict(summary=summary)))
        status = self.call("status", tablet, id=key)
        opened = self.call("reader", tablet, **target)
        self.assertEqual((status["state"], opened["rev"], opened["body"], opened["summary"]),
                         ("done", status["revision"], BODY, summary))
        self.assertCountEqual([(row["kind"], row["id"]) for row in self.call("shelf", phone)["items"]],
                              [("doc", DOC), ("job", key)])
        self.assertEqual([row["id"] for row in self.call("pull", phone)["items"]], [DOC])
        self.assertEqual(self.call("versions", phone, ids=[key, DOC]), {DOC: 1})
        self.assert_denied(404, "not_found", "read", phone, id=key)
        self.assert_denied(404, "not_found", "reader", phone, kind="doc", id=key)
        self.assert_denied(404, "unknown_job", "status", phone, id=DOC)

        marks = MARKS + [{"section": "summary", "paragraph": 0, "note": "小结批注"}]
        reading = dict(**target, rev=opened["rev"], version=opened["version"],
                       section="summary", paragraph=0, marks=marks)
        self.assert_denied(409, "revision_conflict", "reading_save", phone,
                           **dict(reading, rev=submitted["revision"]))
        saved = self.call("reading_save", phone, **reading)
        self.assert_denied(409, "revision_conflict", "reading_save", tablet, **reading)
        scrolled = self.call("reading_save", tablet, **dict(reading, version=saved["version"],
                                                           section="body", paragraph=1))
        reopened = self.call("reader", phone, **target)
        self.assertEqual((reopened["version"], reopened["section"], reopened["paragraph"], reopened["marks"]),
                         (scrolled["version"], "body", 1, marks))
        self.assertEqual(self.call("reader", phone, **TARGET)["marks"], [])
        self.assertEqual(self.call("status", phone, id=key)["revision"], status["revision"])

    def test_owner_and_share_flags_allow_reconnect_to_recheck_cache_eligibility(self):
        for mode in ("team", "cloud"):
            with self.subTest(mode=mode):
                self.open_workspace(mode)
                recipient = self.join()
                phone = self.pair(self.owner, "Synthetic owner phone")["token"]
                created = self.call("put", self.owner, id=DOC, base=0, title="合成资料",
                                    body=BODY, request="cache-source")
                grant = self.call("share", self.owner, id=DOC, rev=created["rev"], scope="member",
                                  member=recipient["id"])
                for operation, payload in (("reader", TARGET), ("read", {"id": DOC})):
                    with self.subTest(operation=operation):
                        for token in (phone, recipient["token"]):
                            result = self.call(operation, token, **payload)
                            self.assertEqual((result.get("owner"), result.get("shared"), result["rev"]),
                                             ("owner", True, grant["rev"]))
                private = self.call("share", self.owner, id=DOC, rev=grant["rev"], scope="private")
                for operation, payload in (("reader", TARGET), ("read", {"id": DOC})):
                    with self.subTest(operation=operation, scope="private"):
                        result = self.call(operation, phone, **payload)
                        self.assertEqual((result.get("owner"), result.get("shared"), result["rev"]),
                                         ("owner", False, private["rev"]))
                self.assert_hidden(recipient["token"])


if __name__ == "__main__":
    unittest.main()
