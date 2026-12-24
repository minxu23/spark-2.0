"""Cloud directory of public sources. Following a source stays private to the follower.

The directory shares feed metadata only. Article text is collected by each member through the
private subscription flow, so unfollowing never touches what a member has already saved.
"""
import json
import time

from . import subscription_history as history
from .subscription_sources import address, limited, readable
from .youtube_gate import on_youtube
from .workspace import emit, require, string, uid

MANAGE = {"public_source_save", "public_source_remove", "public_source_check", "public_review"}
OPERATIONS = MANAGE | {"public_sources", "public_follow", "public_latest", "public_collect", "public_suggest"}
PAGE = 30
INTERVAL = 3600
MAX_PENDING = 20
SCHEMA = """
CREATE TABLE IF NOT EXISTS public_sources(
    id TEXT PRIMARY KEY, name TEXT NOT NULL, kind TEXT NOT NULL, url TEXT NOT NULL, about TEXT NOT NULL,
    revision INTEGER NOT NULL DEFAULT 1, active INTEGER NOT NULL DEFAULT 1, due INTEGER NOT NULL);
CREATE UNIQUE INDEX IF NOT EXISTS active_public_source ON public_sources(kind,url) WHERE active;
CREATE TABLE IF NOT EXISTS public_follows(
    member TEXT NOT NULL REFERENCES members(id), source TEXT NOT NULL REFERENCES public_sources(id),
    PRIMARY KEY(member,source));
CREATE TABLE IF NOT EXISTS public_addresses(
    source TEXT NOT NULL REFERENCES public_sources(id), key TEXT NOT NULL, item TEXT NOT NULL,
    PRIMARY KEY(source,key));
CREATE INDEX IF NOT EXISTS public_address_item ON public_addresses(item);
CREATE TABLE IF NOT EXISTS public_suggestions(
    seq INTEGER PRIMARY KEY AUTOINCREMENT, id TEXT UNIQUE NOT NULL,
    member TEXT NOT NULL REFERENCES members(id), name TEXT NOT NULL, kind TEXT NOT NULL, url TEXT NOT NULL,
    note TEXT NOT NULL, created INTEGER NOT NULL, state TEXT NOT NULL DEFAULT 'pending');
CREATE UNIQUE INDEX IF NOT EXISTS pending_suggestion ON public_suggestions(member,kind,url) WHERE state='pending';
"""


def initialize(c):
    for statement in SCHEMA.split(";"):
        c.execute(statement)


def line(data, name, limit, optional=False):
    if optional and data.get(name) == "":
        return ""
    value = string(data, name, limit).strip()
    require(value.isprintable())
    return value


def kind_of(data):
    kind = data.get("kind")
    require(kind in ("podcast", "info"))
    return kind


def listed(c, kind, url):
    row = c.execute("SELECT id FROM public_sources WHERE kind=? AND url=? AND active", (kind, url)).fetchone()
    return row["id"] if row else None


def active(c, key):
    row = c.execute("SELECT * FROM public_sources WHERE id=? AND active", (key,)).fetchone()
    require(row, 404, "source_not_found")
    return row


def add(c, name, kind, url, about, now):
    key = uid()
    c.execute("INSERT INTO public_sources(id,name,kind,url,about,due) VALUES(?,?,?,?,?,?)",
              (key, name, kind, url, about, now))
    return key


def directory(c, me, manage):
    sources = [dict(row, followed=bool(row["followed"]), active=bool(row["active"]),
                    limited=limited(row["url"])) for row in c.execute("""
        SELECT s.id,s.name,s.kind,s.url,s.about,s.revision,s.active,f.member IS NOT NULL AS followed,
               coalesce(k.checked,0) AS checked, coalesce(k.error,'') AS error
        FROM public_sources s LEFT JOIN public_follows f ON f.source=s.id AND f.member=?
        LEFT JOIN feed_checks k ON k.source=s.id
        WHERE s.active OR f.member IS NOT NULL ORDER BY s.name,s.id""", (me,))]
    fields = "id,name,kind,url,note,created,state"
    result = dict(sources=sources, suggestions=[dict(row) for row in c.execute(
        f"SELECT {fields} FROM public_suggestions WHERE member=? ORDER BY seq DESC LIMIT 50", (me,))])
    if manage:
        # The administrator reviews the suggested address. The suggester is not disclosed here.
        result["review"] = [dict(row) for row in c.execute(
            f"SELECT {fields} FROM public_suggestions WHERE state='pending' ORDER BY seq LIMIT 200")]
    return result


def follow(c, me, data):
    require(set(data) == {"id", "follow"} and type(data["follow"]) is bool)
    key = string(data, "id")
    if data["follow"]:
        active(c, key)
        c.execute("INSERT OR IGNORE INTO public_follows VALUES(?,?)", (me, key))
    else:
        c.execute("DELETE FROM public_follows WHERE member=? AND source=?", (me, key))
    return dict(id=key, followed=data["follow"])


def remember_addresses(c, source):
    """An item keeps its first identity when the publisher moves it, but new copies carry the new address."""
    for row in c.execute("SELECT id,url FROM feed_items WHERE source=? AND video=''", (source,)).fetchall():
        key = history.identity(row["url"])[0]
        if key != row["id"]:
            c.execute("""INSERT INTO public_addresses VALUES(?,?,?) ON CONFLICT(source,key)
                         DO UPDATE SET item=excluded.item""", (source, key, row["id"]))
    c.execute("""DELETE FROM public_addresses WHERE source=? AND rowid IN (
                 SELECT rowid FROM public_addresses WHERE source=? ORDER BY rowid DESC LIMIT -1 OFFSET ?)""",
              (source, source, history.ITEMS_KEPT))


def listed_item(c, key):
    """The item that active sources list under this identity or an address it had. Empty if there is none."""
    row = c.execute("""SELECT i.id FROM feed_items i JOIN public_sources s ON s.id=i.source AND s.active
                       WHERE i.id=? LIMIT 1""", (key,)).fetchone()
    row = row or c.execute("""SELECT min(a.item) AS id FROM public_addresses a JOIN public_sources s ON s.id=a.source
                              AND s.active WHERE a.key=?""", (key,)).fetchone()
    return row["id"] or ""


def private_states(c, me):
    """What this member already did with an item. Never derived from another member's records."""
    documents = history.library(c, me)
    documents.update((row["id"], row["document"]) for row in c.execute(
        "SELECT id,document FROM feed_history WHERE owner=? AND document<>''", (me,)))
    readable = {row["id"] for row in c.execute(
        "SELECT id FROM docs WHERE owner=? AND id NOT IN (SELECT doc FROM trash)", (me,))}
    jobs = history.jobs(c, me)
    waiting = {row["id"] for row in c.execute("""
        SELECT id FROM feed_items WHERE source IN (
            SELECT id FROM subscription_sources WHERE owner=? AND active
            UNION ALL SELECT source FROM feed_single WHERE owner=?)""", (me, me))}

    def state(key):
        keys = [key, *(row["key"] for row in c.execute(
            "SELECT DISTINCT key FROM public_addresses WHERE item=? ORDER BY key", (key,)))]
        return dict(document=next((documents[k] for k in keys if documents.get(k) in readable), ""),
                    job=jobs[key][1] if key in jobs else "", waiting=any(k in waiting for k in keys))
    return state


def latest(c, me, data):
    require(set(data) <= {"source", "after"})
    if "source" in data:
        scope, args = "s.id=?", [active(c, string(data, "source"))["id"]]
    else:
        scope, args = "s.id IN (SELECT source FROM public_follows WHERE member=?)", [me]
    where = ""
    if "after" in data:
        try:
            cursor = json.loads(string(data, "after", 4096))
        except (ValueError, RecursionError):
            cursor = None
        require(type(cursor) is list and len(cursor) == 2 and type(cursor[0]) is int
                and abs(cursor[0]) < 2**63 and isinstance(cursor[1], str))
        where, args = "WHERE at<? OR (at=? AND id>?)", [*args, cursor[0], cursor[0], cursor[1]]
    c.create_function("feed_time", 1, lambda value: history.timestamp(value) or 0)
    # The same article may reach a member through two followed sources. List it once.
    rows = c.execute(f"""SELECT * FROM (
        SELECT i.id,min(i.source) AS source,s.name AS sourceName,s.kind,i.title,i.url,i.video,
               feed_time(i.published) AS at
        FROM feed_items i JOIN public_sources s ON s.id=i.source AND s.active
        WHERE {scope} GROUP BY i.id) {where} ORDER BY at DESC,id LIMIT ?""", (*args, PAGE+1)).fetchall()
    state = private_states(c, me)
    last = rows[PAGE-1] if len(rows) > PAGE else None
    return dict(items=[dict(row, **state(row["id"])) for row in rows[:PAGE]],
                next=json.dumps([last["at"], last["id"]]) if last else None)


def collect(c, me, data):
    """Queue one public item in the member's own inbox. Quota and confirmation apply there."""
    require(set(data) == {"source", "id"})
    source = active(c, string(data, "source"))["id"]
    item = c.execute("SELECT * FROM feed_items WHERE source=? AND id=?",
                     (source, string(data, "id", 256))).fetchone()
    require(item, 404, "item_not_found")
    history.clip(c, me, {"urls": [item["url"]]})
    key = history.identity(item["url"])[0]
    sound = c.execute("""SELECT a.* FROM feed_audio a JOIN public_sources s ON s.id=a.source
                         WHERE a.source=? AND a.id=? AND s.kind='podcast'""", (source, item["id"])).fetchone()
    if sound:
        single = c.execute("SELECT source FROM feed_single WHERE owner=? AND kind='info'", (me,)).fetchone()[0]
        if key != item["id"]:
            # Its page belongs to the whole show, so the entry keeps the identity of its sound.
            c.execute("DELETE FROM feed_items WHERE source=? AND id=? AND title=substr(url,1,500)", (single, key))
            key = item["id"]
            c.execute("INSERT OR IGNORE INTO feed_items VALUES(?,?,?,?,?,?,'','unknown')",
                      (single, key, "", item["title"], item["url"], item["published"]))
        c.execute("INSERT OR REPLACE INTO feed_audio VALUES(?,?,?,?,?,?,?)", (single, key, *tuple(sound)[2:]))
    # A pasted link starts with its address as the title. The directory knows the real one.
    c.execute("""UPDATE feed_items SET title=?,published=? WHERE id=? AND title=substr(url,1,500)
                 AND source IN (SELECT source FROM feed_single WHERE owner=?)""",
              (item["title"], item["published"], key, me))
    return {"item": key}


def suggest(c, me, data, now):
    require(set(data) == {"name", "kind", "url", "note", "confirm"} and data["confirm"] is True)
    name, kind, url = line(data, "name", 128), kind_of(data), readable(address(data))
    note = line(data, "note", 500, optional=True)
    source = listed(c, kind, url)
    if source:
        # Following the listed source replaces a duplicate entry.
        return dict(listed=source)
    previous = c.execute("SELECT id FROM public_suggestions WHERE member=? AND kind=? AND url=? AND state='pending'",
                         (me, kind, url)).fetchone()
    if previous:
        return dict(id=previous["id"], state="pending")
    pending = c.execute("SELECT count(*) FROM public_suggestions WHERE member=? AND state='pending'",
                        (me,)).fetchone()[0]
    require(pending < MAX_PENDING, 429, "suggestion_limit")
    key = uid()
    c.execute("INSERT INTO public_suggestions(id,member,name,kind,url,note,created) VALUES(?,?,?,?,?,?,?)",
              (key, me, name, kind, url, note, now))
    return dict(id=key, state="pending")


def review(c, data, now):
    require(set(data) == {"id", "accept"} and type(data["accept"]) is bool)
    row = c.execute("SELECT * FROM public_suggestions WHERE id=?", (string(data, "id"),)).fetchone()
    require(row, 404, "suggestion_not_found")
    require(row["state"] == "pending", 409, "already_reviewed")
    if not data["accept"]:
        c.execute("UPDATE public_suggestions SET state='declined' WHERE id=?", (row["id"],))
        return dict(id=row["id"], state="declined")
    readable(row["url"])
    source = listed(c, row["kind"], row["url"]) or add(c, row["name"], row["kind"], row["url"], "", now)
    c.execute("UPDATE public_suggestions SET state='accepted' WHERE kind=? AND url=? AND state='pending'",
              (row["kind"], row["url"]))
    return dict(id=row["id"], state="accepted", source=source)


def save(c, data, now):
    name = line(data, "name", 128)
    about = line(data, "about", 300, optional=True)
    if "id" not in data:
        require(set(data) == {"name", "kind", "url", "about"})
        kind, url = kind_of(data), readable(address(data))
        require(not listed(c, kind, url), 409, "duplicate_source")
        return dict(id=add(c, name, kind, url, about, now), revision=1)
    require(set(data) == {"id", "revision", "name", "about"})
    row = current(c, data)
    c.execute("UPDATE public_sources SET name=?,about=?,revision=revision+1 WHERE id=?", (name, about, row["id"]))
    return dict(id=row["id"], revision=row["revision"]+1)


def current(c, data):
    row = active(c, string(data, "id"))
    require(type(data.get("revision")) is int and data["revision"] == row["revision"], 409, "revision_conflict")
    return row


def remove(c, data):
    require(set(data) == {"id", "revision"})
    row = current(c, data)
    c.execute("UPDATE public_sources SET active=0,revision=revision+1 WHERE id=?", (row["id"],))
    return dict(id=row["id"], removed=True)


def call(c, op, user, data, now):
    me, manage = user["id"], user["role"] == "owner"
    if op in MANAGE:
        require(manage, 403, "owner_only")
        if op == "public_source_save":
            result = save(c, data, now)
        elif op == "public_source_remove":
            result = remove(c, data)
        elif op == "public_review":
            result = review(c, data, now)
        else:
            require(set(data) == {"id"})
            result = dict(id=active(c, string(data, "id"))["id"], scheduled=True)
            c.execute("UPDATE public_sources SET due=? WHERE id=?", (now, result["id"]))
        emit(c, me, op, result["id"], at=now)
        return result
    # The owner can read the audit log. Follows, collected items and suggestions stay out of it.
    if op == "public_sources":
        require(not data)
        return directory(c, me, manage)
    if op == "public_follow":
        return follow(c, me, data)
    if op == "public_latest":
        return latest(c, me, data)
    if op == "public_collect":
        return collect(c, me, data)
    return suggest(c, me, data, now)


def due(c, now, youtube=None):
    c.create_function("on_youtube", 1, on_youtube)
    return c.execute("""SELECT s.*,coalesce(k.checked,0) AS checked FROM public_sources s
                        LEFT JOIN feed_checks k ON k.source=s.id
                        WHERE s.active AND s.due<=? AND (? IS NULL OR on_youtube(s.url)=?)
                        ORDER BY s.due,s.id LIMIT 1""", (now, youtube, youtube)).fetchone()


def tick(space, clock=time.time, stop=None, youtube=None):
    """Check one due source for every follower at once, without holding a lock during the request."""
    if space.mode != "cloud" or not space.has_room():
        return False
    from .subscription_flow import _fetch, fetch
    started = int(clock())
    with space.transaction() as c:
        source = due(c, started, youtube)
    if not source:
        return False
    rows = _fetch((fetch.discover, source["url"]))
    with space.transaction() as c:
        if stop and stop.is_set():
            return False
        latest_row = c.execute("SELECT due FROM public_sources WHERE id=? AND active", (source["id"],)).fetchone()
        if not latest_row:
            return True
        history.record_check(c, source, rows, started)
        remember_addresses(c, source["id"])
        # A check requested during this one keeps its earlier time.
        if latest_row["due"] == source["due"]:
            c.execute("UPDATE public_sources SET due=? WHERE id=?", (int(clock())+INTERVAL, source["id"]))
    return True
