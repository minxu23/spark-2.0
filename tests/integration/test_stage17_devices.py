"""Stage 17 G1/G2/G5 HTTP replay, using only synthetic accounts and content."""

import json
import os
import secrets
import shutil
import subprocess
import tempfile
import unittest
from pathlib import Path
from types import SimpleNamespace
from unittest.mock import patch

from packages.foundation import workspace
import test_membership_service


DOC = {"kind": "doc", "id": "stage17-shared"}
BODY = "阶段十七合成正文。\n\n第二段。"
LABEL = "Synthetic phone"
ACCESS_DENIED = (403, "access_denied")
ACCESS_EXPIRED = (*ACCESS_DENIED, {"expired": True})
NOT_FOUND = (404, "not_found")
UNKNOWN_OPERATION = (404, "unknown_operation")

# Required fields from the legacy Mac ServiceConnection.Info and .Document
# decoders at de5f5d5. Replay the current HTTP replies through Swift JSONDecoder.
LEGACY_MAC = """
import Foundation

struct Info: Decodable {
    let version: Int
    let workspace, service, member, role: String
    let paired, episode: Bool
    let remaining: Int
}

struct Document: Decodable {
    let id, owner, title: String
    let rev: Int
    let body: String?
    let archived: Bool
}

struct Replay: Decodable {
    let capabilities: Info
    let document: Document
}

let replay = try JSONDecoder().decode(Replay.self, from: FileHandle.standardInput.readDataToEndOfFile())
precondition(replay.capabilities.version == 1 && replay.capabilities.role == "member")
precondition(replay.capabilities.member == replay.document.owner && !replay.capabilities.paired)
precondition(replay.document.rev == 1 && replay.document.body != nil && !replay.document.archived)
"""


class Stage17Devices:
    serve = test_membership_service.MembershipService.serve
    post = test_membership_service.MembershipService.post

    def setUp(self):
        self.enterContext(patch.dict(os.environ, SPARK_NO_BROWSER="1"))
        self.now = 1_800_000_000
        self.enterContext(patch.object(workspace, "time", SimpleNamespace(time=lambda: self.now)))
        self.root = Path(self.enterContext(tempfile.TemporaryDirectory(prefix="spark-stage17-")))
        self.owner = secrets.token_urlsafe(32)
        # Enable the task API. The only worker steps are the synthetic callbacks below.
        self.space = workspace.Workspace(self.root / "workspace.sqlite", self.mode,
                                         owner=self.owner, enabled=True)
        self.server = self.enterContext(self.serve(self.space))
        self.member = self.join()
        self.primary = self.member["token"]

    def call(self, operation, token, **data):
        status, result = self.post(self.server, operation, token, **data)
        self.assertEqual(status, 200, f"{operation}: HTTP {status}")
        return result

    def reject(self, expected, operation, token, **data):
        code, error, *more = expected
        status, result = self.post(self.server, operation, token, **data)
        self.assertEqual(status, code, operation)
        self.assertTrue(result == dict({"error": error}, **(more[0] if more else {})), f"{operation}: expected only {error}")

    def join(self):
        invite = self.call("invite", self.owner, role="member")
        return self.call("join", invite["invitation"])

    def redeem(self, ticket):
        return self.call("redeem", ticket["pairing"], label=LABEL)

    def device(self, primary):
        return self.redeem(self.call("pair", primary))

    def put(self, key, *, title="阶段十七合成资料", body=BODY):
        return self.call("put", self.primary, id=key, title=title, body=body, base=0, request=key)

    def share(self, rev, recipient):
        return self.call("share", self.primary, id=DOC["id"], rev=rev,
                         scope="member", member=recipient["id"])

    def test_g1_pairing_replacement_replay_revocation_and_expiry(self):
        rev = self.put(DOC["id"])["rev"]
        opened = self.call("reader", self.primary, **DOC)
        write = dict(DOC, rev=rev, version=opened["version"], section="body", paragraph=1, marks=[])
        stale = self.call("pair", self.primary)
        valid = self.call("pair", self.primary)
        self.assertNotEqual(stale["id"], valid["id"])
        self.assertEqual(valid["expires"], self.now + 300)
        self.reject((403, "invalid_pairing"), "redeem", stale["pairing"], label=LABEL)
        first = self.redeem(valid)
        self.assertNotEqual(first["id"], valid["id"])
        self.assertEqual(first["expires"], self.now + 30 * 86400)
        self.reject((403, "invalid_pairing"), "redeem", valid["pairing"], label=LABEL)

        self.now += 1
        second = self.device(self.primary)
        third = self.device(self.primary)
        self.assertEqual(len({first["id"], second["id"], third["id"]}), 3)
        self.assertCountEqual(self.call("devices", self.primary)["items"], [
            dict(id=item["id"], label=LABEL, expires=item["expires"])
            for item in (first, second, third)
        ])

        expiring = self.call("pair", self.primary)
        self.now = expiring["expires"]
        self.reject((403, "invalid_pairing"), "redeem", expiring["pairing"], label=LABEL)

        self.assertEqual(self.call("unpair", self.primary, id=second["id"]), {"revoked": True})
        self.now = first["expires"] - 1
        self.assertEqual(self.call("reader", first["token"], **DOC), opened)
        self.now += 1
        for state, item, answer in (("revoked", second, ACCESS_DENIED), ("expired", first, ACCESS_EXPIRED)):
            with self.subTest(state=state):
                self.reject(answer, "capabilities", item["token"])
                self.reject(answer, "reader", item["token"], **DOC)
                self.reject(answer, "reading_save", item["token"], **write)
        self.assertEqual([row["id"] for row in self.call("devices", self.primary)["items"]], [third["id"]])
        self.assertEqual(self.call("reader", third["token"], **DOC), opened)
        self.assertEqual(self.call("reader", self.primary, **DOC), opened)
        saved = self.call("reading_save", self.primary, **write)
        self.assertEqual(self.call("reader", third["token"], **DOC)["version"], saved["version"])

    def test_g2_reading_parity_and_member_isolation(self):
        phone = self.device(self.primary)["token"]
        other = self.join()
        other_phone = self.device(other["token"])["token"]
        match = "Stage17 matched"
        shared = self.put(DOC["id"], title=match)
        shared = self.share(shared["rev"], other)
        docs = {("doc", DOC["id"]): shared["rev"]}
        for index in range(100):
            key = f"stage17-private-{index:03}"
            docs["doc", key] = self.put(key, title=match)["rev"]
        self.put("stage17-filtered", title="Unmatched title", body="Unmatched synthetic body")
        remaining = self.call("capabilities", self.primary)["remaining"]
        job = self.call("submit", self.primary, video="Stg17_-Test", request="synthetic-job")
        self.assertTrue(self.space.step(lambda _: dict(transcript=BODY, highlights="合成要点", source="youtube")))
        self.assertTrue(self.space.step(lambda _: dict(summary=match)))
        done = self.call("status", phone, id=job["id"])
        self.assertEqual(done["state"], "done")
        docs["job", job["id"]] = done["revision"]

        criteria = dict(query=match, today=self.now)
        page_one = self.call("shelf", self.primary, after="", **criteria)
        self.assertEqual(self.call("shelf", phone, after="", **criteria), page_one)
        self.assertEqual(len(page_one["items"]), 100)
        self.assertTrue(page_one["next"])
        page_two = self.call("shelf", self.primary, after=page_one["next"], **criteria)
        self.assertEqual(self.call("shelf", phone, after=page_one["next"], **criteria), page_two)
        self.assertIsNone(page_two["next"])
        combined = page_one["items"] + page_two["items"]
        self.assertCountEqual([(row["kind"], row["id"], row["rev"]) for row in combined],
                              [(kind, key, rev) for (kind, key), rev in docs.items()])

        original = self.call("read", self.primary, id=DOC["id"])
        self.assertEqual(self.call("read", phone, id=DOC["id"]), original)
        self.assertEqual((original["body"], original["rev"]), (BODY, shared["rev"]))
        for target, section in ((DOC, "body"), (dict(kind="job", id=job["id"]), "summary")):
            with self.subTest(kind=target["kind"]):
                opened = self.call("reader", self.primary, **target)
                self.assertEqual(self.call("reader", phone, **target), opened)
                self.assertEqual((opened["body"], opened["rev"]),
                                 (BODY, docs[target["kind"], target["id"]]))
                self.assertEqual(opened["summary"], match if section == "summary" else "")
                for writer, reader, note in ((self.primary, phone, "主会话批注"),
                                              (phone, self.primary, "设备批注")):
                    marks = [dict(section=section, paragraph=0, note=note)]
                    saved = self.call("reading_save", writer, **target, rev=opened["rev"],
                                      version=opened["version"], section=section, paragraph=0, marks=marks)
                    self.assertEqual(saved["version"], opened["version"] + 1)
                    opened = self.call("reader", reader, **target)
                    self.assertEqual((opened["rev"], opened["body"], opened["version"],
                                      opened["section"], opened["paragraph"], opened["marks"]),
                                     (docs[target["kind"], target["id"]], BODY,
                                      saved["version"], section, 0, marks))

        for token in (other["token"], other_phone):
            with self.subTest(paired=token == other_phone):
                visible = self.call("shelf", token, after="", **criteria)
                self.assertEqual([row["id"] for row in visible["items"]], [DOC["id"]])
                self.assertIsNone(visible["next"])
                self.assertEqual(self.call("read", token, id=DOC["id"])["body"], BODY)
                view = self.call("reader", token, **DOC)
                self.assertEqual((view["rev"], view["marks"], view["version"]), (shared["rev"], [], 0))
                self.reject(NOT_FOUND, "reader", token, kind="job", id=job["id"])
                self.reject(NOT_FOUND, "read", token, id="stage17-private-000")

        for token in (self.primary, phone):
            self.assertEqual(self.call("capabilities", token)["remaining"], remaining - 1)

    def test_g2_primary_device_management_permissions(self):
        device = self.device(self.primary)
        phone = device["token"]
        main = self.call("capabilities", self.primary)
        paired = self.call("capabilities", phone)
        self.assertTrue(main["workspace"])
        for caps, is_paired in ((main, False), (paired, True)):
            self.assertEqual((caps["version"], caps["service"], caps["workspace"],
                              caps["member"], caps["role"]),
                             (1, self.mode, main["workspace"], self.member["id"], "member"))
            self.assertIs(caps["paired"], is_paired)
            self.assertIs(caps["reading"], True)
            for name in ("subscriptionSources", "subscriptionAutomation",
                         "accountSelfService", "publicationHistory"):
                expected = (self.mode == "cloud" if name == "publicationHistory"
                            else not is_paired and (name.startswith("subscription") or self.mode == "cloud"))
                self.assertIs(caps.get(name, False), expected, name)

        source_data = dict(name="Synthetic source", kind="info", url="https://example.invalid/feed",
                           group="Synthetic")
        source = self.call("subscription_save", self.primary, **source_data)
        source_key = dict(id=source["id"], revision=source["revision"])
        self.call("subscription_inbox", self.primary)
        self.reject(ACCESS_DENIED, "subscription_inbox", phone)
        publication = dict(kind="clip", request="synthetic-publish", title="Synthetic title",
                           text=BODY, nickname="Synthetic member", confirm=True)
        published = None
        if self.mode == "cloud":
            published = self.call("publication_publish", self.primary, **publication)
            self.assertEqual(self.call("publication_history", self.primary)["items"], [published])
            self.assertEqual(self.call("account_export", self.primary)["documents"], 0)
        else:
            for operation in ("account_export", "publication_history"):
                self.reject(ACCESS_DENIED, operation, self.primary)

        operations = (
            ("subscription_sources", {}),
            ("subscription_save", dict(source_key, name="Device edit", group="Synthetic")),
            ("subscription_unsubscribe", source_key),
            ("account_export", {}),
            ("account_delete_request", dict(primaryToken=self.primary, confirm=True)),
            ("account_delete_cancel", {}),
        )
        # In Cloud a paired phone publishes for its member. Stage 18 covers what it still may not do.
        if self.mode != "cloud":
            operations += (
                ("publication_list", {}),
                ("publication_history", {}),
                ("publication_publish", dict(publication, request="device-publish")),
                ("publication_withdraw", dict(id="a" * 32, confirm=True)),
            )
        for operation, payload in operations:
            with self.subTest(operation=operation):
                denial = (403, "primary_only") if operation.startswith("subscription_") else ACCESS_DENIED
                self.reject(denial, operation, phone, **payload)
        for operation, payload in (("pair", {}), ("devices", {}), ("unpair", {"id": device["id"]})):
            with self.subTest(operation=operation):
                self.reject((403, "primary_only"), operation, phone, **payload)
        self.assertEqual(self.call("subscription_sources", self.primary)["sources"], [source])
        self.assertEqual(self.call("devices", self.primary)["items"][0]["id"], device["id"])
        self.assertEqual(self.call("capabilities", self.primary)["deletionState"], "active")
        if published:
            self.assertEqual(self.call("publication_history", self.primary)["items"], [published])

    def test_g5_legacy_mac_decodes_current_http_replies(self):
        swift = shutil.which("swift")
        if swift is None:
            self.skipTest("Swift is required to replay the legacy Mac Decodable types")
        self.put(DOC["id"])
        replay = dict(capabilities=self.call("capabilities", self.primary),
                      document=self.call("read", self.primary, id=DOC["id"]))
        script = self.root / "LegacyMac.swift"
        script.write_text(LEGACY_MAC, encoding="utf-8")
        subprocess.run([swift, "-module-cache-path", str(self.root / "module-cache"), str(script)],
                       cwd=self.root, input=json.dumps(replay), text=True, check=True, timeout=90)

    def test_g5_legacy_service_and_reader_fallback(self):
        other = self.join()
        phone = self.device(self.primary)
        rev = self.put(DOC["id"])["rev"]
        real_call = self.space.call

        for legacy in ("missing_continuity", "review_disabled"):
            with self.subTest(legacy=legacy):
                hidden = self.device(other["token"])
                grant = self.share(rev, other)
                self.assertEqual(self.call("reader", hidden["token"], **DOC)["body"], BODY)
                rev = self.call("share", self.primary, id=DOC["id"],
                                rev=grant["rev"], scope="private")["rev"]
                requests = []

                def legacy_service(operation, token, data):
                    requests.append(operation)
                    reply = real_call(operation, token, data)
                    if operation == "capabilities":
                        if legacy == "missing_continuity":
                            reply.pop("continuity")
                        else:
                            reply["continuity"]["review"] = False
                    if operation == "reader" and legacy == "missing_continuity":
                        raise workspace.Problem(*UNKNOWN_OPERATION)
                    if operation == "review_get":
                        raise workspace.Problem(*UNKNOWN_OPERATION)
                    return reply

                # Compatibility probe using the documented v1 client decisions.
                with patch.object(self.space, "call", side_effect=legacy_service):
                    for token in (self.primary, phone["token"]):
                        caps = self.call("capabilities", token)
                        self.assertIs(caps["reading"], True)
                        if legacy == "missing_continuity":
                            self.assertNotIn("continuity", caps)
                        else:
                            self.assertIs(caps["continuity"]["review"], False)
                        continuity = caps.get("continuity", {})
                        if continuity.get("version") == 1 and continuity.get("review") is True:
                            self.call("review_get", token, target=dict(kind="session", id="legacy"))
                        self.assertNotIn("review_get", requests)
                        expected = ["reader", "read"] if legacy == "missing_continuity" else ["reader"]
                        self.assert_reader_replay(token, expected, requests)
                    self.assert_reader_replay(hidden["token"], ["reader"], requests, NOT_FOUND)
                    self.call("unpair", other["token"], id=hidden["id"])
                    self.assert_reader_replay(hidden["token"], ["reader"], requests, ACCESS_DENIED)

    def assert_reader_replay(self, token, expected, requests, denied=None):
        requests.clear()
        status, result = self.post(self.server, "reader", token, **DOC)
        if (status, result.get("error")) == UNKNOWN_OPERATION:
            result = self.call("read", token, id=DOC["id"])
            self.assertNotIn("marks", result)
        if denied is None:
            self.assertEqual(result["body"], BODY)
        else:
            self.assertEqual((status, result), (denied[0], {"error": denied[1]}))
        self.assertEqual(requests, expected)

    def test_g5_account_self_service_and_inactive_isolation(self):
        other = self.join()
        device = self.device(self.primary)["token"]
        doc = self.put(DOC["id"])
        shared = self.share(doc["rev"], other)
        delete = dict(primaryToken=self.primary, confirm=True)
        self.assertEqual(self.call("reader", other["token"], **DOC)["rev"], shared["rev"])

        if self.mode == "team":
            self.assertIs(self.call("capabilities", self.primary)["accountSelfService"], False)
            for token in (self.primary, device):
                for op, payload in (("account_export", {}), ("account_delete_cancel", {}),
                                    ("account_delete_request", delete)):
                    self.reject(ACCESS_DENIED, op, token, **payload)
            self.assertEqual(self.call("reader", device, **DOC)["body"], BODY)
            return

        mark = dict(DOC, rev=shared["rev"], version=0, section="body", paragraph=0, marks=[])
        pending = self.call("account_delete_request", self.primary, **delete)
        self.assertEqual(pending, dict(deletionState="pending", deletionDueAt=self.now + 30 * 86400))
        self.assert_inactive(device, other["token"], mark, "pending")
        self.assertEqual(self.call("account_delete_cancel", self.primary)["deletionState"], "active")
        self.assertEqual(self.call("reader", device, **DOC)["version"], 0)
        self.assertEqual(self.call("reader", other["token"], **DOC)["body"], BODY)

        pending = self.call("account_delete_request", self.primary, **delete)
        self.now = pending["deletionDueAt"] - 1
        self.assertEqual(self.call("capabilities", self.primary)["deletionState"], "pending")
        self.now += 1
        self.assert_inactive(device, other["token"], mark, "frozen")
        self.reject((403, "account_frozen"), "account_delete_cancel", self.primary)

    def assert_inactive(self, device, other, mark, state):
        caps = self.call("capabilities", self.primary)
        self.assertEqual(caps["deletionState"], state)
        for name in ("reading", "episode", "subscriptionSources",
                     "subscriptionAutomation", "publicationHistory"):
            self.assertIs(caps[name], False, name)
        for name in ("recent", "personal", "review", "handoff"):
            self.assertIs(caps["continuity"][name], False, name)
        denial = (403, "account_" + state)
        # Any device paired before the request reaches its own 30-day deadline
        # at or before freeze. Pending still exercises the account gate directly.
        device_denial = ACCESS_DENIED if state == "frozen" else denial
        self.reject(device_denial, "capabilities", device)
        for token in (self.primary, device):
            for operation, payload in (("reader", DOC), ("read", {"id": DOC["id"]}),
                                       ("reading_save", mark), ("shelf", {}), ("personal_get", {"target": DOC}),
                                       ("account_export", {}), ("publication_history", {})):
                with self.subTest(state=state, paired=token == device, operation=operation):
                    self.reject(device_denial if token == device else denial, operation, token, **payload)
        self.reject(NOT_FOUND, "reader", other, **DOC)
        self.reject(NOT_FOUND, "read", other, id=DOC["id"])
        self.assertEqual(self.call("shelf", other)["items"], [])
        self.assertTrue(self.call("capabilities", other)["reading"])


class Stage17TeamDevices(Stage17Devices, unittest.TestCase):
    mode = "team"


class Stage17CloudDevices(Stage17Devices, unittest.TestCase):
    mode = "cloud"


if __name__ == "__main__":
    unittest.main()
