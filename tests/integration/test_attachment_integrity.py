import base64
import hashlib
import json
import tempfile
import unittest
from io import BytesIO
from pathlib import Path
from types import SimpleNamespace
from unittest.mock import Mock

from packages.foundation import assets
from packages.foundation.workspace import Problem, Workspace
from servers.service import Handler, Session


OWNER_TOKEN = "test-owner-attachment-integrity-only"


def attachment(name, body=b"original"):
    return dict(name=name, data=base64.b64encode(body).decode(),
                sha256=hashlib.sha256(body).hexdigest())


class AttachmentIntegrity:
    def setUp(self):
        root = Path(self.enterContext(tempfile.TemporaryDirectory()))
        self.path = root / "service.sqlite"
        self.space = Workspace(self.path, self.mode, OWNER_TOKEN)
        self.owner = Session(self.space, OWNER_TOKEN)

    def write(self, request, *, base=0, body="original body", **fields):
        return self.owner("put", id="doc", title="Title", body=body, base=base,
                          request=request, **fields)

    def expect_problem(self, code, reason, call, *args, **kwargs):
        with self.assertRaises(Problem) as error:
            call(*args, **kwargs)
        self.assertEqual((error.exception.code, str(error.exception)), (code, reason))

    def invite(self):
        invitation = self.owner("invite", role="member")["invitation"]
        member = self.space.call("join", invitation, {})
        return member["id"], Session(self.space, member["token"])

    def test_exact_replay_preserves_the_committed_revision(self):
        original = [attachment("Cafe\u0301.png")]
        first = self.write("first", attachments=original)
        self.assertEqual(first, dict(id="doc", rev=1))
        self.assertEqual(self.write("first", attachments=original), first)
        self.assertEqual(self.owner("read", id="doc")["attachments"], original)

        replacement = [attachment("replacement.png", b"new data")]
        second = self.write("second", base=1, body="new body", attachments=replacement)
        self.assertEqual(second, dict(id="doc", rev=2))
        reopened = Session(Workspace(self.path, self.mode), OWNER_TOKEN)
        self.assertEqual(reopened("put", id="doc", title="Title", body="original body", base=0,
                                  request="first", attachments=original), first)
        current = reopened("read", id="doc")
        self.assertEqual((current["rev"], current["body"], current["attachments"]),
                         (second["rev"], "new body", replacement))

    def test_changed_request_and_stale_base_preserve_document(self):
        original = [attachment("same.png")]
        changed = [attachment("same.png", b"new bytes")]
        self.write("first", attachments=original)
        before = self.owner("read", id="doc")
        self.expect_problem(409, "request_changed", self.write, "first", attachments=changed)
        self.expect_problem(409, "revision_conflict", self.write, "stale", body="stale body",
                            attachments=changed)
        self.assertEqual(self.owner("read", id="doc"), before)

    def test_invalid_attachments_preserve_document_and_request_key(self):
        self.write("first", attachments=[attachment("old.png")])
        before = self.owner("read", id="doc")
        valid = attachment("new.png")
        invalid_names = ("", " \u3000", ".hidden", "..", "../x", "a/b", "a\\b", "C:x",
                         "a\0b", "a\nb", "a\x7fb", "a\x85b", "a\u202eb", "a\ud800b", 7)
        invalid_lists = [
            None, {}, [None], [{"name": "missing.png"}], [dict(valid, extra=True)],
            [dict(valid, data=7)], [dict(valid, data="")], [dict(valid, data="!")],
            [dict(valid, sha256=7)],
            [attachment("Café.png"), attachment("Cafe\u0301.png")],
            [attachment("Photo.png"), attachment("PHOTO.png")],
            [attachment("Café.png"), attachment("CAFE\u0301.PNG")],
            *[[valid, dict(valid, name=name)] for name in invalid_names],
        ]
        for invalid in invalid_lists:
            with self.subTest(attachments=invalid):
                self.expect_problem(400, "invalid_request", self.write, "retry", base=1,
                                    body="proposed body", attachments=invalid)
                self.assertEqual(self.owner("read", id="doc"), before)

        wrong_hash = dict(attachment("bad.png"), sha256="0" * 64)
        self.expect_problem(400, "checksum_mismatch", self.write, "retry", base=1,
                            body="proposed body", attachments=[valid, wrong_hash])
        self.assertEqual(self.owner("read", id="doc"), before)
        self.assertEqual(self.write("retry", base=1, attachments=[valid])["rev"], 2)
        self.assertEqual(self.owner("read", id="doc")["attachments"], [valid])

    def test_attachment_limits_and_replacement(self):
        chunk = b"x" * (assets.MAX_BYTES // 32)
        at_limit = [attachment(f"{index:02}.bin", chunk) for index in range(32)]
        self.write("first", attachments=at_limit)
        too_many = [attachment(f"{index:02}.bin") for index in range(33)]
        self.expect_problem(400, "invalid_request", self.write, "bad", base=1, attachments=too_many)
        too_large = [*at_limit[:-1], attachment("31.bin", chunk + b"x")]
        self.expect_problem(413, "attachment_limit", self.write, "bad", base=1, attachments=too_large)
        one_large = [attachment("photo.jpg", b"x" * (assets.MAX_BYTES + 1))]
        self.expect_problem(413, "attachment_limit", self.write, "bad", base=1, attachments=one_large)
        self.assertEqual(self.owner("read", id="doc")["rev"], 1)
        self.write("keep", base=1)
        self.assertEqual(self.owner("read", id="doc")["attachments"], at_limit)
        self.write("clear", base=2, attachments=[])
        self.assertEqual(self.owner("read", id="doc")["attachments"], [])

    def test_corrupt_attachment_fails_the_entire_read(self):
        original = [attachment("a.png"), attachment("z.png")]
        self.write("first", attachments=original)
        before = self.owner("read", id="doc")
        faults = ((b"tampered", original[1]["sha256"]),
                  (b"original", "0" * 64), ("original", original[1]["sha256"]))
        for body, digest in faults:
            with self.subTest(body=body, digest=digest):
                with self.space.transaction() as db:
                    db.execute("UPDATE assets SET body=?, digest=? WHERE doc=? AND name=?",
                               (body, digest, "doc", "z.png"))
                self.expect_problem(500, "attachment_corrupt", self.owner, "read", id="doc")
                self.assert_corruption_response()
                self.assertEqual(self.write("first", attachments=original), dict(id="doc", rev=1))
                self.expect_problem(409, "revision_conflict", self.write, "stale",
                                    attachments=[attachment("uncommitted.png")])
                with self.space.transaction() as db:
                    stored = db.execute("SELECT body, digest FROM assets WHERE doc=? AND name=?",
                                        ("doc", "z.png")).fetchone()
                    self.assertEqual(tuple(stored), (body, digest))
                    db.execute("UPDATE assets SET body=?, digest=? WHERE doc=? AND name=?",
                               (b"original", original[1]["sha256"], "doc", "z.png"))
                self.assertEqual(self.owner("read", id="doc"), before)

    def assert_corruption_response(self):
        # Exercise the HTTP handler without opening a socket.
        content = b'{"id":"doc"}'
        headers = (f"POST /v1/read HTTP/1.0\r\nAuthorization: Bearer {OWNER_TOKEN}\r\n"
                   f"Content-Type: application/json\r\nContent-Length: {len(content)}\r\n\r\n")
        connection = Mock()
        connection.makefile.return_value = BytesIO(headers.encode() + content)
        Handler(connection, ("127.0.0.1", 0), SimpleNamespace(space=self.space))
        response = b"".join(call.args[0] for call in connection.sendall.call_args_list)
        headers, _, body = response.partition(b"\r\n\r\n")
        self.assertEqual(headers.splitlines()[0].split()[1], b"500")
        self.assertEqual(json.loads(body), {"error": "attachment_corrupt"})

    def test_lost_access_blocks_attachment_reads(self):
        member_id, member = self.invite()
        original = [attachment("shared.png")]
        self.write("first", attachments=original)
        grant = self.owner("share", id="doc", rev=1, scope="member", member=member_id)
        self.assertEqual(member("read", id="doc")["attachments"], original)
        rejected = [attachment("invalid.png", b"new"), dict(attachment("bad.png"), sha256="bad")]
        self.expect_problem(400, "checksum_mismatch", self.write, "bad", base=grant["rev"],
                            attachments=rejected)
        self.assertEqual(member("read", id="doc")["attachments"], original)

        private = self.owner("share", id="doc", rev=grant["rev"], scope="private")
        self.expect_problem(404, "not_found", member, "read", id="doc")
        self.assertEqual(member("pull")["items"], [])

        self.owner("share", id="doc", rev=private["rev"], scope="member", member=member_id)
        self.assertEqual(member("read", id="doc")["attachments"], original)
        self.owner("revoke", id=member_id)
        self.expect_problem(403, "access_denied", member, "read", id="doc")
        self.expect_problem(403, "access_denied", member, "pull")
        self.assertEqual(self.owner("read", id="doc")["attachments"], original)


class TeamAttachmentIntegrity(AttachmentIntegrity, unittest.TestCase):
    mode = "team"


class CloudAttachmentIntegrity(AttachmentIntegrity, unittest.TestCase):
    mode = "cloud"
