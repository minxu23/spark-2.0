"""Explicit public snapshots, independent of document grants and team sharing."""
import re

from .workspace import emit, require, string, uid

OPERATIONS = {"publication_publish", "publication_history", "publication_withdraw", "publication_list"}
PAGE = 30
FIELDS = "id,kind,title,text,nickname,created,withdrawn,seq"


def initialize(c):
    # Permanent ordinal makes a stable cursor across restarts and VACUUM.
    # Keeping these snapshots separate prevents accidental public visibility.
    c.execute("""CREATE TABLE IF NOT EXISTS legacy_publications(
        ordinal INTEGER PRIMARY KEY AUTOINCREMENT, id TEXT UNIQUE NOT NULL,
        author TEXT NOT NULL REFERENCES members(id),
        source_kind TEXT NOT NULL CHECK(source_kind IN ('note','reflection','recommendation')),
        source_id TEXT NOT NULL, title TEXT NOT NULL, text TEXT NOT NULL, nickname TEXT NOT NULL,
        created INTEGER NOT NULL CHECK(created>0), withdrawn INTEGER NOT NULL CHECK(withdrawn>=0),
        suppressed INTEGER NOT NULL DEFAULT 0 CHECK(suppressed IN (0,1)),
        UNIQUE(source_kind,source_id))""")
    c.execute("CREATE INDEX IF NOT EXISTS legacy_by_member ON legacy_publications(author,ordinal)")
    c.execute("""CREATE TABLE IF NOT EXISTS publications(
        seq INTEGER PRIMARY KEY AUTOINCREMENT, id TEXT UNIQUE NOT NULL,
        author TEXT NOT NULL REFERENCES members(id), request TEXT NOT NULL,
        kind TEXT NOT NULL, title TEXT NOT NULL, text TEXT NOT NULL, nickname TEXT NOT NULL,
        created INTEGER NOT NULL, withdrawn INTEGER NOT NULL DEFAULT 0,
        UNIQUE(author,request))""")
    c.execute("CREATE INDEX IF NOT EXISTS publication_history ON publications(author,seq)")
    c.execute("CREATE INDEX IF NOT EXISTS publication_live ON publications(seq) WHERE withdrawn=0")


def field(data, name, limit):
    value = string(data, name, limit)
    require(not re.search(r"[\x00-\x08\x0b\x0c\x0e-\x1f\x7f-\x9f\ud800-\udfff]", value))
    require(name == "text" or not re.search(r"[\r\n\t\u2028\u2029]", value))
    return value


def publish(c, me, data, now):
    require(set(data) == {"request", "kind", "title", "text", "nickname", "confirm"}
            and data["confirm"] is True and data["kind"] in ("annotation", "clip"))
    request = field(data, "request", 128)
    values = (data["kind"], field(data, "title", 256), field(data, "text", 50000),
              field(data, "nickname", 64))
    previous = c.execute(f"SELECT {FIELDS} FROM publications WHERE author=? AND request=?",
                         (me, request)).fetchone()
    if previous:
        require(tuple(previous[k] for k in ("kind", "title", "text", "nickname")) == values,
                409, "request_conflict")
        return dict(previous)
    key = uid()
    c.execute("""INSERT INTO publications(id,author,request,kind,title,text,nickname,created)
                 VALUES(?,?,?,?,?,?,?,?)""", (key, me, request, *values, now))
    return dict(c.execute(f"SELECT {FIELDS} FROM publications WHERE id=?", (key,)).fetchone())


def withdraw(c, me, data, now):
    require(set(data) == {"id", "confirm"} and data["confirm"] is True)
    key = field(data, "id", 32)
    require(re.fullmatch("[0-9a-f]{32}", key))
    row = c.execute("SELECT withdrawn FROM publications WHERE author=? AND id=?", (me, key)).fetchone()
    require(row, 404, "publication_not_found")
    if not row["withdrawn"]:
        c.execute("UPDATE publications SET withdrawn=? WHERE author=? AND id=?", (now, me, key))
    return dict(id=key, withdrawn=row["withdrawn"] or now)


def page(c, data, author, now):
    require(set(data) <= {"before"})
    where, args = ("author=?", [author]) if author else (
        """withdrawn=0 AND author IN (
            SELECT id FROM members WHERE active=1 AND (expires=0 OR expires>?)
            AND role IN ('owner','member') AND NOT EXISTS (
                SELECT 1 FROM account_deletions WHERE member=members.id))""", [now])
    before = data.get("before", 2**63-1)
    require(type(before) is int and 0 < abs(before) < 2**63)
    rows = []
    if before < 0:
        require(author and c.execute(
            "SELECT 1 FROM legacy_publications WHERE author=? AND ordinal=?",
            (author, -before)).fetchone())
    else:
        if "before" in data:
            where += " AND seq<?"
            args.append(before)
        rows = c.execute(f"SELECT {FIELDS} FROM publications WHERE {where} "
                         "ORDER BY seq DESC LIMIT ?", (*args, PAGE + 1)).fetchall()
    if author and len(rows) <= PAGE:
        # New posts precede the historical archive. Never expose 1.0 identifiers.
        rows.extend(c.execute("""
            SELECT id,CASE source_kind WHEN 'recommendation' THEN 'clip' ELSE 'annotation' END AS kind,
                   title,text,nickname,created,withdrawn,-ordinal AS seq,source_kind AS legacyKind
              FROM legacy_publications WHERE author=? AND suppressed=0 AND ordinal>?
             ORDER BY ordinal LIMIT ?""", (author, max(0,-before), PAGE+1-len(rows))).fetchall())
    return dict(items=[dict(row) for row in rows[:PAGE]],
                next=rows[PAGE-1]["seq"] if len(rows) > PAGE else None)


def call(c, op, me, data, now):
    if op == "publication_publish":
        result = publish(c, me, data, now)
    elif op == "publication_withdraw":
        result = withdraw(c, me, data, now)
    else:
        result = page(c, data, me if op == "publication_history" else None, now)
    emit(c, me, op, result.get("id", ""), at=now)
    return result
