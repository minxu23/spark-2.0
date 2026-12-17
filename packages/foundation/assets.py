"""Small attachments are part of a revision. Their names are labels, never server paths."""
import base64
import binascii
import hashlib
from .workspace import require, string


def save(db, doc, items):
    require(type(items) is list and len(items) <= 32)
    seen = set()
    total = 0
    db.execute("DELETE FROM assets WHERE doc=?", (doc,))
    for item in items:
        require(type(item) is dict and set(item) == {"name", "data", "sha256"})
        name = string(item, "name", 180)
        require(not name.startswith(".") and not any(x in name for x in ("/", "\\", ":", "\0")))
        require(name.casefold() not in seen)
        seen.add(name.casefold())
        try:
            raw = base64.b64decode(string(item, "data", 6_000_000), validate=True)
        except (binascii.Error, ValueError):
            require(False)
        total += len(raw)
        require(total <= 4 * 1024 * 1024, 413, "attachment_limit")
        digest = hashlib.sha256(raw).hexdigest()
        require(item["sha256"] == digest, 400, "checksum_mismatch")
        db.execute("INSERT INTO assets VALUES(?,?,?,?)", (doc, name, raw, digest))


def read(db, doc):
    return [dict(name=row["name"], data=base64.b64encode(row["body"]).decode(), sha256=row["digest"])
            for row in db.execute("SELECT * FROM assets WHERE doc=? ORDER BY name", (doc,))]
