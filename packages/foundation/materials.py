"""The shelf as research sees it, and how far a member has read. The formats are in contracts/formats/material.json.

Everything here belongs to one member and is made from what that member may open now, so nobody learns of anything else.
"""
import math

from . import reading
from .workspace import Problem, require, string

CHANGES = ("material_changes", "material_text")
OPERATIONS = (*CHANGES, "reading_progress")
# Nobody reads changes that are older than so many.
KEPT = 20_000
PAGE = 500
SCHEMA = """
CREATE TABLE IF NOT EXISTS material_feeds(
    member TEXT PRIMARY KEY, last INTEGER NOT NULL DEFAULT 0, trimmed INTEGER NOT NULL DEFAULT 0, progress INTEGER NOT NULL DEFAULT 0,
    filled INTEGER NOT NULL DEFAULT 0);
CREATE TABLE IF NOT EXISTS material_seen(
    member TEXT, material TEXT, revision TEXT NOT NULL, open INTEGER NOT NULL, gone INTEGER NOT NULL DEFAULT 0,
    PRIMARY KEY(member,material)) WITHOUT ROWID;
CREATE TABLE IF NOT EXISTS material_log(
    member TEXT, sequence INTEGER, material TEXT NOT NULL, kind TEXT NOT NULL, revision TEXT, at INTEGER NOT NULL,
    PRIMARY KEY(member,sequence)) WITHOUT ROWID;
CREATE TABLE IF NOT EXISTS read_progress(
    member TEXT, material TEXT, fraction REAL NOT NULL, updated INTEGER NOT NULL, sequence INTEGER NOT NULL,
    PRIMARY KEY(member,material)) WITHOUT ROWID;
CREATE INDEX IF NOT EXISTS read_progress_order ON read_progress(member,sequence);
"""


def name(kind, key):
    """One name for an article or an episode. The id of an article is the same on the devices of its owner."""
    return key if kind == "doc" else "job:" + key


def resource(material):
    return ("job", material[4:]) if material.startswith("job:") else ("doc", material)


def epoch(db):
    """Changes when an older backup was restored, because numbers that were given out before may come again."""
    restored = db.execute("SELECT id FROM restores ORDER BY rowid DESC LIMIT 1").fetchone()
    return restored[0] if restored else db.execute("SELECT id FROM identity").fetchone()[0]


def library(db, me, now):
    """What this member may open now: name, revision, and whether research may use it.

    The revision of an article is the one in which its present text was saved. Sharing and titles leave it as it is.
    What others shared can be read here. It is not sent to a model of the reader's choice, and neither is a report that quotes it."""
    args = dict(me=me, guest=False, now=now)
    db.create_function("has_text", 1, reading.has_text)
    found = {}
    for row in db.execute(f"""SELECT d.id, coalesce(x.since,d.rev) AS since, d.owner=:me
                              AND NOT EXISTS (SELECT 1 FROM report_access WHERE report=d.id) AS own
                              FROM (SELECT d.id,d.rev,d.owner {reading.LISTED}) d LEFT JOIN doc_texts x ON x.doc=d.id""", args):
        if not row["id"].startswith("job:"):
            found[row["id"]] = str(row["since"]), bool(row["own"])
    for row in db.execute(f"SELECT j.id, coalesce(v.revision,1) AS rev {reading._JOB}", args):
        found[name("job", row["id"])] = str(row["rev"]), True
    return found


def _feed(db, me):
    db.execute("INSERT OR IGNORE INTO material_feeds(member) VALUES(?)", (me,))
    return db.execute("SELECT * FROM material_feeds WHERE member=?", (me,)).fetchone()


def update(db, me, now, found=None):
    """Compare with the last time and number what changed. The first list is where everything starts and changes nothing."""
    found = library(db, me, now) if found is None else found
    feed = _feed(db, me)
    before = {row["material"]: row for row in db.execute("SELECT * FROM material_seen WHERE member=?", (me,))}
    last, changes = feed["last"], []

    def note(material, kind, revision):
        if feed["filled"]:
            changes.append((me, last + len(changes) + 1, material, kind, revision, now))

    for material, (revision, usable) in found.items():
        old = before.get(material)
        if old and not old["gone"] and (old["revision"], bool(old["open"])) == (revision, usable):
            continue
        db.execute("INSERT OR REPLACE INTO material_seen VALUES(?,?,?,?,0)", (me, material, revision, usable))
        if not old:
            note(material, "added", revision)
            continue
        if old["revision"] != revision:
            note(material, "revised", revision)
        if old["gone"]:
            # It was away for a while, as an article in the trash. That makes it nothing new.
            if not usable:
                note(material, "withdrawn", revision)
            elif old["revision"] == revision:
                note(material, "granted", revision)
        elif bool(old["open"]) != usable:
            note(material, "granted" if usable else "withdrawn", revision)
    for material, old in before.items():
        if material not in found and not old["gone"]:
            db.execute("UPDATE material_seen SET gone=1 WHERE member=? AND material=?", (me, material))
            note(material, "removed", None)
    db.executemany("INSERT INTO material_log VALUES(?,?,?,?,?,?)", changes)
    last += len(changes)
    trimmed = max(feed["trimmed"], last - KEPT)
    if trimmed > feed["trimmed"]:
        db.execute("DELETE FROM material_log WHERE member=? AND sequence<=?", (me, trimmed))
    if changes or not feed["filled"]:
        db.execute("UPDATE material_feeds SET last=?,trimmed=?,filled=1 WHERE member=?", (last, trimmed, me))
    return last


def changes_after(db, me, cursor, limit):
    feed, life = _feed(db, me), epoch(db)
    here = dict(epoch=life, sequence=feed["last"])
    if cursor is None:
        return dict(changes=[], next=here, hasMore=False, isReset=False)
    require(type(cursor) is dict and set(cursor) == {"epoch", "sequence"} and type(cursor["sequence"]) is int)
    string(cursor, "epoch")
    if cursor["epoch"] != life or not feed["trimmed"] <= cursor["sequence"] <= feed["last"]:
        return dict(changes=[], next=here, hasMore=False, isReset=True)
    rows = db.execute("SELECT * FROM material_log WHERE member=? AND sequence>? ORDER BY sequence LIMIT ?",
                      (me, cursor["sequence"], limit + 1)).fetchall()
    items = [{key: row[key] for key in ("sequence", "material", "kind", "revision", "at") if row[key] is not None} for row in rows[:limit]]
    return dict(changes=items, next=dict(epoch=life, sequence=items[-1]["sequence"] if items else feed["last"]),
                hasMore=len(rows) > limit, isReset=False)


def opened(db, me, material, now):
    """The material as this member may open it now, or 404. It says the same of what is gone and of what belongs to others."""
    kind, key = resource(material)
    return reading.material(db, dict(me=me, guest=False, now=now), dict(kind=kind, id=key), now=now)


def title(db, material):
    """For a list of names. Whoever asks has made sure that the member may open it."""
    if material.startswith("job:"):
        row = db.execute(f"SELECT {reading._TITLE} FROM jobs j LEFT JOIN job_titles t ON t.job=j.id WHERE j.id=?", (material[4:],)).fetchone()
    else:
        row = db.execute("SELECT title FROM docs WHERE id=?", (material,)).fetchone()
    return row[0] if row else ""


def text(db, me, material, revision, now):
    """The paragraphs of exactly this version, or None."""
    try:
        item = opened(db, me, material, now)
    except Problem as problem:
        if problem.code != 404:
            raise
        return None
    since = db.execute("SELECT since FROM doc_texts WHERE doc=?", (item["id"],)).fetchone() if item["kind"] == "doc" else None
    present = str(since["since"] if since else item["rev"])
    usable = item["owner"] == me and not (item["kind"] == "doc" and db.execute("SELECT 1 FROM report_access WHERE report=?", (item["id"],)).fetchone())
    if present != revision or not usable:
        return None
    section = "body" if reading.has_text(item["body"]) else "summary"
    return dict(kind=item["kind"], id=item["id"], rev=item["rev"], title=item["title"], section=section, paragraphs=reading.paragraphs(item[section]))


def progress(db, me, data, now):
    """How far articles were read, for the other devices of the member. The later one counts, whichever arrives first."""
    require(set(data) == {"items", "after"})
    items, after = data["items"], data["after"]
    require(type(items) is dict and len(items) <= PAGE and type(after) is int and after >= 0)
    sequence = _feed(db, me)["progress"]
    if after > sequence:
        # An older backup was restored, and the numbers begin lower again. Everything is told once more.
        after = 0
    missing, found = [], library(db, me, now) if items else {}
    for material, one in items.items():
        require(0 < len(material) <= 160 and type(one) is dict and set(one) == {"fraction", "updated"})
        fraction, updated = one["fraction"], one["updated"]
        require(type(fraction) in (int, float) and math.isfinite(fraction) and 0 <= fraction <= 1)
        # In milliseconds. A clock may be ahead by five minutes.
        require(type(updated) is int and 0 < updated <= now * 1000 + 300_000)
        old = db.execute("SELECT updated FROM read_progress WHERE member=? AND material=?", (me, material)).fetchone()
        if old and old["updated"] >= updated:
            continue
        if material not in found:
            missing.append(material)
            continue
        sequence += 1
        db.execute("INSERT OR REPLACE INTO read_progress VALUES(?,?,?,?,?)", (me, material, float(fraction), updated, sequence))
    db.execute("UPDATE material_feeds SET progress=? WHERE member=?", (sequence, me))
    rows = db.execute("SELECT * FROM read_progress WHERE member=? AND sequence>? ORDER BY sequence LIMIT ?", (me, after, PAGE + 1)).fetchall()
    told = {row["material"]: dict(fraction=row["fraction"], updated=row["updated"]) for row in rows[:PAGE]}
    return dict(items=told, missing=missing, next=rows[:PAGE][-1]["sequence"] if rows else after, hasMore=len(rows) > PAGE)


def call(db, op, user, data, now):
    me = user["id"]
    require(user["role"] in ("owner", "member"), 403, "read_only")
    db.create_function("doc_hash", 1, reading.doc_hash)
    db.create_function("has_text", 1, reading.has_text)
    if op == "reading_progress":
        return progress(db, me, data, now)
    if op == "material_text":
        require(set(data) == {"material", "revision"})
        found = text(db, me, string(data, "material", 160), string(data, "revision"), now)
        return dict(paragraphs=found["paragraphs"] if found else None)
    require(set(data) <= {"after", "limit"})
    limit = data.get("limit", PAGE)
    require(type(limit) is int and 0 < limit <= PAGE)
    update(db, me, now)
    return changes_after(db, me, data.get("after"), limit)
