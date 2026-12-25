"""Explicit public snapshots, independent of document grants and team sharing."""
import json
import re

from . import nicknames
from .public_marks import LIVE
from .public_text import LIMIT
from .workspace import check_revision, emit, require, string, uid

OPERATIONS = {"publication_publish", "publication_history", "publication_withdraw", "publication_list",
              "publication_prepare", "publication_hide", "publication_picture", "nickname_assign"}
PAGE = 30
# A page ends early after this many characters, so that long articles do not add up to a huge reply.
PAGE_TEXT = 1_000_000
ANNOTATION = 50_000
FIELDS = "id,kind,title,text,nickname,created,withdrawn,seq,url,hidden," \
         "(SELECT count(*) FROM publication_pictures WHERE publication=publications.id) AS pictures"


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
    # The migration tool calls this with plain tuples instead of named rows.
    columns = {row[1] for row in c.execute("PRAGMA table_info(publications)")}
    # item and anchor locate an annotation beside the public article. picked holds the chosen attachment
    # names for the retry check. None of the three is ever returned.
    for name in ("url", "item", "anchor", "picked"):
        if name not in columns:
            c.execute(f"ALTER TABLE publications ADD COLUMN {name} TEXT NOT NULL DEFAULT ''")
    if "hidden" not in columns:
        c.execute("ALTER TABLE publications ADD COLUMN hidden INTEGER NOT NULL DEFAULT 0")
    c.execute("""CREATE TABLE IF NOT EXISTS publication_pictures(
        publication TEXT NOT NULL REFERENCES publications(id), position INTEGER NOT NULL,
        type TEXT NOT NULL, body BLOB NOT NULL, PRIMARY KEY(publication,position))""")
    c.execute("CREATE INDEX IF NOT EXISTS publication_article ON publications(item) WHERE item<>''")
    c.execute("CREATE INDEX IF NOT EXISTS publication_history ON publications(author,seq)")
    c.execute("CREATE INDEX IF NOT EXISTS publication_live ON publications(seq) WHERE withdrawn=0")
    nicknames.initialize(c)


def field(data, name, limit):
    value = string(data, name, limit)
    require(not re.search(r"[\x00-\x08\x0b\x0c\x0e-\x1f\x7f-\x9f\ud800-\udfff]", value))
    require(name == "text" or not re.search(r"[\r\n\t\u2028\u2029]", value))
    return value


def view(row, private=()):
    # Clients released before these fields receive the original shape unless a value is set.
    return {key: row[key] for key in row.keys()
            if key not in private and (key not in ("url", "hidden", "pictures") or row[key])}


def own_document(c, me, key, now):
    from . import reports
    row = c.execute("SELECT * FROM docs WHERE id=? AND owner=? AND id NOT IN (SELECT doc FROM trash)",
                    (key, me)).fetchone()
    require(row and not reports.closed(c, key, me, False, now), 404, "not_found")
    return row


def prepare(c, user, data, now):
    from . import public_marks, public_pictures
    from .public_text import origin, page, prepare as public_copy
    if set(data) == {"anchor"}:
        # One paragraph for an annotation, without the inline notes that a synced copy may carry.
        material, quote, item, _ = public_marks.anchor(c, user, data["anchor"], now)
        video = material.get("video")
        url = "https://www.youtube.com/watch?v=" + video if video else material.get("page") or origin(material["body"][:4096].split("\n\n")[0]) or page(material["body"][:4096])[0]
        return dict(title=" ".join(material["title"].split())[:256], quote=quote, url=url, listed=bool(item))
    require(set(data) == {"id"} or set(data) == {"id", "placed"} and data["placed"] is True)
    row = own_document(c, user["id"], string(data, "id"), now)
    pictures = public_pictures.available(c, row["id"])
    if "placed" in data:
        # Number 1 in the text is the first picture in the list. Pictures without a place come last.
        copy = public_copy(row["title"], row["body"], [picture["name"] for picture in pictures])
        order = copy.pop("order")
        pictures = [pictures[index] for index in [*order, *(i for i in range(len(pictures)) if i not in order)]]
    else:
        copy = public_copy(row["title"], row["body"])
    return dict(copy, rev=row["rev"], pictures=pictures,
                heic=public_pictures.heic_count(c, row["id"]))


def picture(c, user, data, now):
    """A picture as readers receive it: from a post, or from the author's document before publishing."""
    from . import public_pictures
    me = user["id"]
    if "document" in data:
        require(set(data) == {"document", "rev", "name"})
        row = own_document(c, me, string(data, "document"), now)
        check_revision(row, data)
        return public_pictures.encoded(*public_pictures.load(c, row["id"], string(data, "name", 180)))
    require(set(data) == {"id", "position"} and type(data["position"]) is int and 0 <= data["position"] < 100)
    row = c.execute(f"""SELECT type,body FROM publication_pictures JOIN publications ON id=publication
        WHERE id=? AND position=? AND (author=? OR (withdrawn=0 AND (hidden=0 OR ?) AND author IN {LIVE}))""",
        (string(data, "id"), data["position"], me, user["role"] == "owner", now)).fetchone()
    require(row, 404, "picture_not_found")
    return public_pictures.encoded(row["type"], row["body"])


def publish(c, user, data, now):
    from . import public_marks, public_pictures
    me = user["id"]
    require({"request", "kind", "title", "text", "nickname", "confirm"} <= set(data)
            <= {"request", "kind", "title", "text", "nickname", "confirm", "url", "source", "pictures", "anchor"}
            and data["confirm"] is True and data["kind"] in ("annotation", "clip"))
    request = field(data, "request", 128)
    values = (data["kind"], field(data, "title", 256), field(data, "text", LIMIT if data["kind"] == "clip" else ANNOTATION),
              nicknames.clean(field(data, "nickname", 64)), "")
    if "url" in data:
        from .subscription_sources import address
        values = (*values[:-1], address(data))
    names = data.get("pictures", [])
    require(type(names) is list and len(names) <= public_pictures.LIMIT and all(type(name) is str for name in names)
            and len(set(names)) == len(names) and (not names or "source" in data))
    picked = json.dumps(names, ensure_ascii=False) if names else ""
    require("anchor" not in data or data["kind"] == "annotation")
    previous = c.execute(f"SELECT {FIELDS},picked FROM publications WHERE author=? AND request=?",
                         (me, request)).fetchone()
    if previous:
        # Posts from before names were cleaned keep the original spelling.
        same = {**dict(previous), "nickname": nicknames.clean(previous["nickname"])}
        require(tuple(same[k] for k in ("kind", "title", "text", "nickname", "url")) == values
                and previous["picked"] == picked, 409, "request_conflict")
        return view(previous, private=("picked",))
    nicknames.claim(c, user, values[3], now)
    pictures, item, anchor = [], "", ""
    if "source" in data:
        # The confirmed preview came from this version of the author's own document.
        source = data["source"]
        require(type(source) is dict and set(source) == {"id", "rev"})
        row = own_document(c, me, string(source, "id"), now)
        check_revision(row, source)
        pictures = [public_pictures.load(c, row["id"], name) for name in names]
    if "anchor" in data:
        _, _, item, anchor = public_marks.anchor(c, user, data["anchor"], now)
    key = uid()
    c.execute("""INSERT INTO publications(id,author,request,kind,title,text,nickname,url,created,picked,item,anchor)
                 VALUES(?,?,?,?,?,?,?,?,?,?,?,?)""", (key, me, request, *values, now, picked, item, anchor))
    c.executemany("INSERT INTO publication_pictures VALUES(?,?,?,?)",
                  [(key, position, kind, raw) for position, (kind, raw) in enumerate(pictures)])
    return view(c.execute(f"SELECT {FIELDS} FROM publications WHERE id=?", (key,)).fetchone())


def withdraw(c, me, data, now):
    require(set(data) == {"id", "confirm"} and data["confirm"] is True)
    key = field(data, "id", 32)
    require(re.fullmatch("[0-9a-f]{32}", key))
    row = c.execute("SELECT withdrawn FROM publications WHERE author=? AND id=?", (me, key)).fetchone()
    require(row, 404, "publication_not_found")
    if not row["withdrawn"]:
        c.execute("UPDATE publications SET withdrawn=? WHERE author=? AND id=?", (now, me, key))
    return dict(id=key, withdrawn=row["withdrawn"] or now)


def hide(c, data):
    """Remove a post from the square, or restore it. The author keeps the record in their history."""
    require(set(data) == {"id", "hidden", "confirm"} and data["confirm"] is True and type(data["hidden"]) is bool)
    key = string(data, "id")
    found = c.execute("UPDATE publications SET hidden=? WHERE id=?", (data["hidden"], key))
    require(found.rowcount, 404, "publication_not_found")
    return dict(id=key, hidden=data["hidden"])


def page(c, data, author, now, hidden=0, manage=False):
    """The square, or one member's own history. Only the owner of the workspace learns who wrote a post."""
    require(set(data) <= {"before"})
    where, args = ("author=?", [author]) if author else (
        f"""withdrawn=0 AND hidden={hidden} AND author IN {LIVE}""", [now])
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
        fields = FIELDS + ",author" if manage else FIELDS
        rows = c.execute(f"SELECT {fields} FROM publications WHERE {where} "
                         "ORDER BY seq DESC LIMIT ?", (*args, PAGE + 1)).fetchall()
    if author and len(rows) <= PAGE:
        # New posts precede the historical archive. Never expose 1.0 identifiers.
        rows.extend(c.execute("""
            SELECT id,CASE source_kind WHEN 'recommendation' THEN 'clip' ELSE 'annotation' END AS kind,
                   title,text,nickname,created,withdrawn,-ordinal AS seq,source_kind AS legacyKind
              FROM legacy_publications WHERE author=? AND suppressed=0 AND ordinal>?
             ORDER BY ordinal LIMIT ?""", (author, max(0,-before), PAGE+1-len(rows))).fetchall())
    count = size = 0
    for row in rows[:PAGE]:
        size += len(row["text"])
        if count and size > PAGE_TEXT:
            break
        count += 1
    return dict(items=[view(row) for row in rows[:count]],
                next=rows[count-1]["seq"] if len(rows) > count else None)


def call(c, op, user, data, now):
    me, manage = user["id"], user["role"] == "owner"
    if op == "publication_hide":
        require(manage, 403, "owner_only")
        result = hide(c, data)
    elif op == "nickname_assign":
        require(manage, 403, "owner_only")
        result = nicknames.assign(c, data, now)
    elif op == "publication_prepare":
        result = prepare(c, user, data, now)
    elif op == "publication_picture":
        # Viewing is not an administrative event. Logging it would record who looked at what.
        return picture(c, user, data, now)
    elif op == "publication_publish":
        result = publish(c, user, data, now)
    elif op == "publication_withdraw":
        result = withdraw(c, me, data, now)
    elif op == "publication_history":
        result = page(c, data, me, now)
    else:
        hidden = data.get("hidden", False)
        require(type(hidden) is bool)
        require(manage or not hidden, 403, "owner_only")
        result = page(c, {key: value for key, value in data.items() if key != "hidden"}, None, now, int(hidden), manage)
    # The owner can read the audit log. Reading the square or preparing a draft stays out of it.
    if op in ("publication_publish", "publication_withdraw", "publication_hide", "nickname_assign"):
        emit(c, me, op, result["id"], at=now)
    return result
