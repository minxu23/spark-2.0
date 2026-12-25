"""Public notes beside a public article, and anonymous highlight counts.

Every member reads a private copy. Copies are matched by article address and by a digest of the
paragraph, so a count never carries text and an edited paragraph simply stops matching.
"""
import re
import unicodedata

from . import exact_marks, reading
from . import subscription_history as history
from .public_sources import listed_item
from .public_text import LIMIT, prepare
from .workspace import Problem, fingerprint, require, string

OPERATIONS = {"public_marks", "public_count"}
# Every paragraph is compared inside a transaction. Longer texts cannot be published either.
MAX_PARAGRAPHS = 20_000
SCHEMA = """
CREATE TABLE IF NOT EXISTS public_counting(
    member TEXT NOT NULL REFERENCES members(id), item TEXT NOT NULL, kind TEXT NOT NULL, resource TEXT NOT NULL,
    PRIMARY KEY(member,item));
CREATE TABLE IF NOT EXISTS public_highlights(
    item TEXT NOT NULL, digest TEXT NOT NULL, member TEXT NOT NULL REFERENCES members(id),
    PRIMARY KEY(item,digest,member));
"""
# Withdrawn access, expiry and a pending account deletion all hide a member's public traces.
LIVE = """(SELECT id FROM members WHERE active=1 AND (expires=0 OR expires>?) AND role IN ('owner','member')
           AND NOT EXISTS (SELECT 1 FROM account_deletions WHERE member=members.id))"""


# A copy in the trash or a removed task no longer counts.
PRESENT = """EXISTS (SELECT 1 FROM public_counting p WHERE p.member=h.member AND p.item=h.item AND (
           (p.kind='doc' AND EXISTS (SELECT 1 FROM docs WHERE id=p.resource AND owner=p.member)
            AND NOT EXISTS (SELECT 1 FROM trash WHERE doc=p.resource)) OR
           (p.kind='job' AND EXISTS (SELECT 1 FROM jobs WHERE id=p.resource AND owner=p.member))))"""


def initialize(c):
    for statement in SCHEMA.split(";"):
        c.execute(statement)


def paragraphs(text):
    # Same split as the readers, so that indexes agree.
    return [part.strip(reading._EDGE) for part in re.split(r"\n[ \t]*\n+", text) if reading.has_text(part)]


def comparable(material):
    return len(material["body"]) <= LIMIT * 2 and len(paragraphs(material["body"])) <= MAX_PARAGRAPHS


def quotation(text):
    """The paragraph as every copy has it, without the member's inline notes. Empty if that is unclear."""
    try:
        return prepare("", text)["text"]
    except Problem:
        return ""


def digest(text):
    clean = " ".join(unicodedata.normalize("NFC", quotation(text)).split())
    return fingerprint(clean) if clean else ""


def own(c, user, data, now):
    key = dict(kind=data.get("kind"), id=string(data, "id"))
    material = reading.call(c, "reader", user, key, now)
    require(material["owner"] == user["id"], 404, "not_found")
    return material


def article(c, me, material):
    """The shared identity of this copy, or an empty string when no public source lists the article."""
    if not comparable(material):
        return ""
    if material["kind"] == "job":
        key = "yt:" + material["video"] if material.get("video") else material.get("episode", "")
    else:
        row = c.execute("SELECT id FROM feed_history WHERE owner=? AND document=?", (me, material["id"])).fetchone()
        key = row["id"] if row else history.header_item(material["body"][:4096])
    return listed_item(c, key) if key else ""


def sync(c, user, data, now):
    """Mirror the saved highlights of an article while its owner takes part in the count."""
    me = user["id"]
    row = c.execute("SELECT item FROM public_counting WHERE member=? AND kind=? AND resource=?",
                    (me, data.get("kind"), data.get("id"))).fetchone()
    if not row:
        return
    c.execute("DELETE FROM public_highlights WHERE member=? AND item=?", (me, row["item"]))
    material = own(c, user, data, now)
    if not comparable(material):
        return
    parts = paragraphs(material["body"])
    # A mark whose words are gone from the text has no paragraph any more.
    marks = [*material["marks"], *exact_marks.load(c, me, material).values()]
    marked = {digest(parts[mark["paragraph"]]) for mark in marks if mark["section"] == "body" and "paragraph" in mark}
    c.executemany("INSERT INTO public_highlights VALUES(?,?,?)",
                  [(row["item"], value, me) for value in marked if value])


def anchor(c, user, data, now):
    """Check an annotation's position against the author's current copy."""
    require(type(data) is dict and set(data) == {"kind", "id", "rev", "paragraph"})
    material = own(c, user, data, now)
    require(type(data["rev"]) is int and data["rev"] == material["rev"], 409, "revision_conflict")
    parts, index = paragraphs(material["body"]), data["paragraph"]
    require(type(index) is int and 0 <= index < len(parts))
    quote = quotation(parts[index])
    require(quote, 409, "private_notes_unresolved")
    return material, quote, article(c, user["id"], material), digest(parts[index])


def marks(c, user, data, now):
    require(set(data) == {"kind", "id"})
    me, material = user["id"], own(c, user, data, now)
    item = article(c, me, material)
    counting = bool(c.execute("SELECT 1 FROM public_counting WHERE member=? AND kind=? AND resource=?",
                               (me, material["kind"], material["id"])).fetchone())
    if not item:
        # A member who joined before the source was removed still needs to see that and leave.
        return dict(listed=False, counting=counting, counts=[], notes=[])
    positions = {}
    for index, part in enumerate(paragraphs(material["body"])):
        positions.setdefault(digest(part), []).append(index)
    positions.pop("", None)
    # Only paragraphs this member already has are reported. Others would reveal that a different text exists.
    counts = [dict(paragraph=index, count=row["n"]) for row in c.execute(
        f"SELECT digest,count(*) AS n FROM public_highlights h WHERE item=? AND member IN {LIVE} AND {PRESENT} GROUP BY digest",
        (item, now)) for index in positions.get(row["digest"], [])[:1]]
    from .publications import FIELDS, view
    notes = []
    for row in c.execute(f"""SELECT {FIELDS},author,anchor FROM publications WHERE item=? AND withdrawn=0
                             AND hidden=0 AND author IN {LIVE} ORDER BY seq DESC LIMIT 100""", (item, now)):
        found = positions.get(row["anchor"], [])
        # As on the square, only the owner of the workspace learns who wrote it.
        note = view(row, private=("anchor",) if user["role"] == "owner" else ("author", "anchor"))
        # Repeated or edited paragraphs cannot be located with certainty.
        notes.append(dict(note, paragraph=found[0] if len(found) == 1 else None, mine=row["author"] == me))
    return dict(listed=True, counting=counting, counts=sorted(counts, key=lambda row: row["paragraph"]), notes=notes)


def count(c, user, data, now):
    require(set(data) == {"kind", "id", "count"} and type(data["count"]) is bool)
    me, material = user["id"], own(c, user, data, now)
    item = article(c, me, material)
    if data["count"]:
        require(item, 409, "not_public")
        # Another copy of the same article hands over to this one, so a member counts once.
        c.execute("DELETE FROM public_counting WHERE member=? AND kind=? AND resource=?",
                  (me, data["kind"], material["id"]))
        c.execute("INSERT OR REPLACE INTO public_counting VALUES(?,?,?,?)", (me, item, data["kind"], material["id"]))
        sync(c, user, data, now)
    else:
        # Leaving must work even after the source is gone.
        items = [row["item"] for row in c.execute(
            "SELECT item FROM public_counting WHERE member=? AND kind=? AND resource=?",
            (me, data["kind"], material["id"]))]
        for table in ("public_counting", "public_highlights"):
            c.executemany(f"DELETE FROM {table} WHERE member=? AND item=?", [(me, value) for value in items])
    return marks(c, user, dict(kind=data["kind"], id=data["id"]), now)


def call(c, op, user, data, now):
    # Like follows, participation stays out of the audit log that the owner can read.
    return marks(c, user, data, now) if op == "public_marks" else count(c, user, data, now)
