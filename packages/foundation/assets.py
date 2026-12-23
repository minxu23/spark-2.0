"""Small attachments are part of a revision. Their names are labels, never server paths."""
import base64
import binascii
import hashlib
import unicodedata

from .workspace import require, string

# All attachments of one revision. Encoded, they still fit in one request together with a long text.
MAX_BYTES = 10 * 1024 * 1024
MAX_ENCODED = (MAX_BYTES + 2) // 3 * 4


def validated_rows(doc, items):
    require(type(items) is list and len(items) <= 32)
    seen = set()
    rows = []
    total = 0
    for item in items:
        require(type(item) is dict and set(item) == {"name", "data", "sha256"})
        name = string(item, "name", 180)
        require(not name.startswith(".") and not any(char in name for char in "/\\:"))
        require(not any(unicodedata.category(char) in ("Cc", "Cf", "Cs") for char in name))
        # Match Spark's private-file name comparison while retaining the submitted spelling.
        key = unicodedata.normalize("NFC", unicodedata.normalize("NFD", name).casefold())
        require(key not in seen)
        seen.add(key)
        require(type(item["sha256"]) is str)
        # Report an oversized file as such, before the length check inside string().
        require(type(item["data"]) is not str or len(item["data"]) <= MAX_ENCODED, 413, "attachment_limit")
        try:
            raw = base64.b64decode(string(item, "data", MAX_ENCODED), validate=True)
        except (binascii.Error, ValueError):
            require(False)
        total += len(raw)
        require(total <= MAX_BYTES, 413, "attachment_limit")
        digest = hashlib.sha256(raw).hexdigest()
        require(item["sha256"] == digest, 400, "checksum_mismatch")
        rows.append((doc, name, raw, digest))

    return rows


def save(db, doc, items):
    rows = validated_rows(doc, items)
    db.execute("DELETE FROM assets WHERE doc=?", (doc,))
    db.executemany("INSERT INTO assets VALUES(?,?,?,?)", rows)


def read(db, doc):
    attachments = []
    for row in db.execute("SELECT name, body, digest FROM assets WHERE doc=? ORDER BY name", (doc,)):
        raw, digest = row["body"], row["digest"]
        require(type(raw) is bytes and hashlib.sha256(raw).hexdigest() == digest,
                500, "attachment_corrupt")
        attachments.append(dict(name=row["name"], data=base64.b64encode(raw).decode(), sha256=digest))
    return attachments
