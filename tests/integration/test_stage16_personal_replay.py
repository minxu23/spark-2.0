"""An unrelated edit must not rebase a saved position onto a new document."""
import unittest
import json
import secrets
import tempfile
from pathlib import Path
from packages.foundation.workspace import Workspace, Problem


class PositionReplay(unittest.TestCase):
    def test_position_provenance(self):
        for mode in ("team", "cloud"):
            with self.subTest(mode=mode), tempfile.TemporaryDirectory() as root:
                token = secrets.token_urlsafe(32)
                space = Workspace(Path(root) / "example.sqlite", mode, owner=token)
                target = dict(kind="doc", id="sample")
                def write(base, text):
                    return space.call("put", token, dict(id="sample", title="资料", body=text,
                                      base=base, request=f"edit-{base}"))["rev"]
                def state():
                    return space.call("personal_get", token, dict(target=target))
                old = write(0, "甲\n\n乙")
                change = dict(target=target, sourceRev=old, baseVersion=0, request="position-one",
                              set=dict(positions=dict(body=dict(section="body", paragraph=1))))
                accepted = space.call("personal_patch", token, change)
                self.assertNotIn("rev", change["set"]["positions"]["body"])
                saved = state()["fields"]["positions"]
                self.assertEqual(saved["body"]["rev"], old)
                new = write(old, "甲")
                space.call("personal_patch", token, dict(target=target, sourceRev=new,
                           baseVersion=1, request="star-new", set=dict(starred=True)))
                current = state()
                self.assertTrue(current["fields"]["starred"])
                self.assertNotIn("positions", current["fields"])
                with space.transaction() as db:
                    row = db.execute("SELECT fields FROM personal_state WHERE resource='sample'").fetchone()
                    fields = json.loads(row["fields"])
                    self.assertEqual(fields["positions"], saved)
                    del fields["positions"]["body"]["rev"]
                    db.execute("UPDATE personal_state SET fields=? WHERE resource='sample'", (json.dumps(fields),))
                self.assertEqual(state(), current)
                self.assertEqual(space.call("personal_patch", token, change), accepted)
                with self.assertRaises(Problem) as failure:
                    space.call("personal_patch", token, dict(target=target, sourceRev=new,
                               baseVersion=2, request="stale-position",
                               set=dict(positions=saved)))
                self.assertEqual(failure.exception.code, 409)
                self.assertEqual(state(), current)
                # Replace an old offset without exceeding the final storage limit.
                with space.transaction() as db:
                    fields["positions"] = {f"old{i}": dict(paragraph=0) for i in range(32)}
                    db.execute("UPDATE personal_state SET fields=? WHERE resource='sample'", (json.dumps(fields),))
                replacement = dict(target=target, sourceRev=new, baseVersion=2, request="replace",
                                   set=dict(positions=dict(body=dict(paragraph=0))))
                with self.assertRaises(Problem) as full:
                    space.call("personal_patch", token, replacement)
                self.assertEqual(full.exception.code, 400)
                space.call("personal_patch", token, dict(replacement, remove=["positions.old0"]))
                self.assertEqual(state()["fields"]["positions"], {"body": dict(paragraph=0, rev=new)})
