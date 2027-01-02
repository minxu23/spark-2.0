"""What a phone needs around the shelf: labels, collected lists, counts and today's brief. No model runs here."""
import json
import math
import re
from urllib.parse import parse_qsl, urlsplit

from . import folding, reading
from .workspace import require

OPERATIONS = ("shelf_facets", "brief", "label", "related", "mark_read", "home") + ("look_back", "noted", "topics", "topic_merge", "topic_restore", "review_find", "sources", "folds")
CATEGORIES = ("播客", "会议", "信息", "论文", "剪藏", "简报", "随手记", "报告")
LISTS = ("starred", "later", "unread", "notes", "recent")
SORTS = ("", "title", "unread")
BRIEF_ITEMS = 3
EXCERPT = 160
RELATED = 5           # materials named beside an article
COMPARED = 1000       # the newest ones that are looked at for it
PICKS = 3             # materials recommended at once
OPENED = 3            # materials named as opened last
GIFT_DAYS = 7         # for so long a shared article counts as just received
SOURCES = 400         # sources listed on the page that browses them
VISIT = 1800          # seconds without a word from a device, after which it comes back as a new visit

SCHEMA = """
CREATE TABLE IF NOT EXISTS material_labels(
    kind TEXT NOT NULL CHECK(kind IN ('doc','job')), id TEXT NOT NULL,
    category TEXT NOT NULL, source TEXT NOT NULL, PRIMARY KEY(kind,id));
CREATE TABLE IF NOT EXISTS visits(
    member TEXT NOT NULL, device TEXT NOT NULL, since INTEGER, seen INTEGER NOT NULL, PRIMARY KEY(member,device));
"""

# Only the owner sees where a material came from. A subscription name can be private.
_ROWS = f"""
 SELECT x.kind,x.id,x.title,x.rev,x.updated,x.owner,x.shared,
  COALESCE(NULLIF(l.category,''),CASE x.kind WHEN 'job' THEN '播客' ELSE '' END) category,
  CASE WHEN x.owner=:me THEN COALESCE(l.source,'') ELSE '' END source,
  COALESCE(json_extract(p.fields,'$.read'),0) read,
  COALESCE(json_extract(p.fields,'$.starred'),0) starred,
  COALESCE(json_extract(p.fields,'$.later'),0) later,
  x.kind='doc' AND x.id IN (SELECT doc FROM digest_pages) overview
 FROM (
  SELECT {reading._DOC_FIELDS},d.owner,(d.team OR EXISTS(
   SELECT 1 FROM grants g WHERE g.doc=d.id AND g.expires>:now)) shared
  {reading.LISTED} AND (:query='' OR matches(d.title) OR matches(d.body))
  UNION ALL
  SELECT {reading._JOB_FIELDS},j.owner,0 shared
  {reading._JOB} AND (:query='' OR matches({reading._TITLE}) OR matches(j.summary) OR matches(j.transcript))
 ) x
 LEFT JOIN material_labels l ON l.kind=x.kind AND l.id=x.id
 LEFT JOIN personal_state p ON p.member=:me AND p.kind=x.kind AND p.resource=x.id
"""
# Paragraph notes belong to one version of the text, exact marks to all of them. The unary plus keeps SQLite from hashing texts without any notes.
_NOTES = """COALESCE((SELECT json_array_length(r.state,'$.marks') FROM reading_state r
 WHERE r.member=:me AND r.kind=x.kind AND r.resource=x.id AND +r.content=CASE x.kind
  WHEN 'doc' THEN (SELECT content_hash(body,'') FROM docs WHERE id=x.id)
  ELSE (SELECT content_hash(transcript,summary) FROM jobs WHERE id=x.id) END),0)
 +(SELECT count(*) FROM exact_marks e WHERE e.member=:me AND e.kind=x.kind AND e.resource=x.id)"""
_OPENED = """COALESCE((SELECT a.confirmed_at FROM continuity_activities a
 WHERE a.member=:me AND a.type='reading' AND a.kind=x.kind AND a.target_id=x.id),0)"""
_LIST = {
    "": "1",
    "starred": "starred",
    "later": "later",
    "unread": "NOT read AND NOT overview",
    "notes": f"({_NOTES})>0",
    "recent": f"{_OPENED}>0",
}
# Every order is a pair, the kind and the id. The smaller one comes first.
_ORDER = {
    "": ("0", "-updated"),
    "title": ("name_key(title)", "0"),
    "unread": ("read", "-updated"),
    "recent": ("0", f"-{_OPENED}"),
}


# One-off clips have no subscription to name.
_FEEDS = """(SELECT id,owner,name,0 single,CASE WHEN id IN (SELECT source FROM meetings) THEN '会议' WHEN kind='podcast' THEN '播客' ELSE '信息' END category
              FROM subscription_sources
             UNION ALL SELECT source,owner,'',1,CASE kind WHEN 'podcast' THEN '播客' ELSE '剪藏' END
              FROM feed_single)"""


def initialize(db):
    """Label what subscriptions collected before labels existed. An existing label, even an empty one, stays."""
    db.execute(f"""
        INSERT OR IGNORE INTO material_labels
        SELECT 'doc',h.document,s.category,s.name
        FROM feed_history h JOIN docs d ON d.id=h.document AND d.owner=h.owner
        JOIN feed_items i ON i.id=h.id JOIN {_FEEDS} s ON s.id=i.source AND s.owner=h.owner
        WHERE NOT EXISTS (SELECT 1 FROM material_labels WHERE kind='doc' AND id=h.document)
        ORDER BY s.single,s.name
    """)
    db.execute(f"""
        INSERT OR IGNORE INTO material_labels
        SELECT 'job',j.id,CASE s.category WHEN '会议' THEN '会议' ELSE '播客' END,s.name
        FROM (SELECT id,owner,CASE WHEN json_valid(payload) THEN json_extract(payload,'$.video') END video
              FROM jobs WHERE (request LIKE 'feed-%' OR request LIKE 'auto-%')
               AND NOT EXISTS (SELECT 1 FROM material_labels WHERE kind='job' AND id=jobs.id)) j
        JOIN feed_items i ON i.id='yt:'||j.video JOIN {_FEEDS} s ON s.id=i.source AND s.owner=j.owner
        ORDER BY s.single,s.name
    """)


def label_feed(db, kind, key, source):
    """A subscription knows its own category and name, so nothing is guessed from the title."""
    db.execute(f"""INSERT OR IGNORE INTO material_labels
                   SELECT ?,?,CASE WHEN ?='job' AND s.category<>'会议' THEN '播客' ELSE s.category END,s.name FROM {_FEEDS} s WHERE s.id=?""",
               (kind, key, kind, source))


def label(db, key, data):
    """Keep the labels of an older client that does not send them. An empty text clears one."""
    given = {name: data[name] for name in ("category", "source") if name in data}
    if not given:
        return
    if "category" in given:
        require(given["category"] in ("", *CATEGORIES))
    if "source" in given:
        source = given["source"]
        require(isinstance(source, str) and len(source) <= 200 and not re.search(r"[\x00-\x1f\x7f-\x9f\u2028\u2029]", source))
        given["source"] = source.strip()
    saved = db.execute("SELECT category,source FROM material_labels WHERE kind='doc' AND id=?", (key,)).fetchone()
    values = dict(dict(saved) if saved else dict(category="", source=""), **given)
    db.execute("INSERT OR REPLACE INTO material_labels VALUES('doc',?,?,?)",
               (key, values["category"], values["source"]))


def relabel(db, data, args):
    """Label an article that is already here. Its text, revision, shares and notes stay as they are."""
    require(not args["guest"], 403, "read_only")
    require({"id", "category", "source"} == set(data) and isinstance(data["id"], str))
    require(db.execute("""SELECT 1 FROM docs WHERE id=? AND owner=?
                          AND NOT EXISTS (SELECT 1 FROM trash WHERE doc=docs.id)""",
                       (data["id"], args["me"])).fetchone(), 404, "not_found")
    label(db, data["id"], data)
    saved = db.execute("SELECT category,source FROM material_labels WHERE kind='doc' AND id=?", (data["id"],)).fetchone()
    return dict(id=data["id"], category=saved["category"], source=saved["source"])


def capabilities(available, mode, role):
    enabled = bool(available and mode in ("team", "cloud"))
    return dict(version=1, labels=enabled and role != "guest", filters=enabled,
                lists=enabled and role != "guest", brief=enabled, related=enabled, series=enabled, folding=enabled and role != "guest", pins=enabled and role != "guest",
                markRead=enabled and role != "guest", sources=enabled and role != "guest", home=enabled and role != "guest", lookBack=enabled and role != "guest",
                visits=enabled and role != "guest", sizes=enabled)


def mark_read(db, data, args):
    """Mark what a list shows as read, all at once. What went away in the meantime is left out."""
    require(not args["guest"], 403, "read_only")
    require(set(data) == {"items"} and type(data["items"]) is list and 0 < len(data["items"]) <= 100)
    for item in data["items"]:
        require(type(item) is dict and set(item) == {"kind", "id"} and item["kind"] in ("doc", "job")
                and isinstance(item["id"], str) and 0 < len(item["id"]) <= 128)
    _prepare(db, args)
    keys = json.dumps([item["kind"] + ":" + item["id"] for item in data["items"]], ensure_ascii=False)
    rows = db.execute(f"""SELECT kind,id,rev FROM ({_ROWS}) x WHERE NOT read
                          AND kind||':'||id IN (SELECT value FROM json_each(:keys))""", dict(args, keys=keys)).fetchall()
    for kind, key, rev in rows:
        db.execute("""INSERT INTO personal_state(member,kind,resource,version,source_rev,fields,confirmed_at)
                      VALUES(:me,:kind,:key,1,:rev,'{"read": true}',:now) ON CONFLICT(member,kind,resource) DO UPDATE SET
                      version=version+1, source_rev=excluded.source_rev, confirmed_at=excluded.confirmed_at,
                      fields=json_set(fields,'$.read',json('true'))""",
                   dict(me=args["me"], kind=kind, key=key, rev=rev, now=args["now"]))
    return dict(marked=len(rows))


def visit(db, user, device, data, now):
    """When this device was here before, and how much is new since. Every device has its own answer, a sign-in without one shares another."""
    require(user["role"] != "guest", 403, "read_only")
    require(not data)
    args = dict(me=user["id"], guest=False, now=now, device=device or "")
    db.execute("DELETE FROM visits WHERE member=:me AND device<>'' AND device NOT IN (SELECT id FROM devices WHERE member=:me)", args)
    saved = db.execute("SELECT since,seen FROM visits WHERE member=:me AND device=:device", args).fetchone()
    # Asking again while the visit lasts, as after a lost answer, does not make everything old.
    since = saved and (saved["since"] if now - saved["seen"] < VISIT else saved["seen"])
    db.execute("INSERT OR REPLACE INTO visits VALUES(:me,:device,:since,:now)", dict(args, since=since))
    if since is None:
        return dict(since=None, count=0)
    db.create_function("doc_hash", 1, reading.doc_hash)
    db.create_function("has_text", 1, reading.has_text)
    _prepare(db, args)
    count = db.execute(f"SELECT count(*) FROM ({_ROWS}) x WHERE updated>:since AND NOT overview", dict(args, since=since)).fetchone()[0]
    return dict(since=since, count=count)


def _content_hash(body, summary):
    return reading.content_key(reading.normalized(body), reading.normalized(summary))


def _prose(text):
    """A text without its front matter and code blocks."""
    text = re.sub(r"\A\ufeff?---\n.*?\n---\n", "", text, flags=re.S)
    return re.sub(r"^ {0,3}(```|~~~).*?(?:^ {0,3}\1[`~]*[ \t]*$|\Z)", "", text, flags=re.S | re.M)


def _excerpt(text, limit=EXCERPT):
    """The first words a reader would see: no front matter, headings, pictures, quote marks or link addresses."""
    text = _prose(reading.normalized(text))
    text = re.sub(r"!\[\[[^\[\]\n]{0,300}\]\]|!\[[^\[\]]{0,300}\]\([^)]{0,6000}\)", "", text)
    text = re.sub(r"\[\[(?:[^\[\]|\n]{0,300}\|)?([^\[\]|\n]{0,300})\]\]", r"\1", text)
    text = re.sub(r"\[([^\[\]]{0,2000})\]\([^)]{0,6000}\)", r"\1", text)
    lines = []
    for line in text.split("\n"):
        line = re.sub(r"^\s*(?:>\s*|[-*+]\s+|\d+\.\s+)*", "", line)
        if re.match(r"#{1,6}\s|\|", line) or re.fullmatch(r"(?:链接|来源|url|URL)[:：]\s*\S+\s*|[-*_\s]*", line) \
                or line.startswith(("原网页：", "发表于：", "时长：", "作者：")) or line == "这里只存了链接，没有抓取正文。":
            continue
        lines.append(re.sub(r"[*`]+|==|~~", "", line))
        if sum(map(len, lines)) > limit:
            break
    words = " ".join(" ".join(lines).split())
    return words if len(words) <= limit else words[:limit - 1].rstrip() + "…"


# The same words as in the clients. Whoever sees the row may read the text, and so the address in it.
_LINK = re.compile(r"""(?:- )?(?:原网页|原文链接|链接|url|source_url|link)[:：]\s*["'<]?(https?://[^\s"'<>]+)""", re.I)


# An address with one of these lets anybody in who has it, such as that of a paid podcast.
_SECRET = re.compile(r"(?:^|[_-])(?:token|key|apikey|auth|authorization|secret|sig|signature|password|passwd|pwd|pass|credential|session|sid|jwt|code)(?:$|[_-])", re.I)


def _link(text):
    """The page that an article names as its origin. Only its beginning speaks of that, and a list of several pages has none."""
    lines = [line for line in reading.normalized(text).split("\n") if line][:20]
    found = {match[1] for match in map(_LINK.match, lines) if match}
    return link if len(found) == 1 and may_be_told(link := found.pop()) else ""


def may_be_told(link):
    """Whether everybody may see the address, because it lets nobody in."""
    if len(link) > 2048:
        return False
    try:
        parts = urlsplit(link)
        names = [name for name, _ in parse_qsl(parts.query, keep_blank_values=True)]
    except ValueError:
        return False
    return "@" not in parts.netloc and not any(map(_SECRET.search, names))


def _marks(db, args, asked):
    """What the member's own materials are gathered into, for a client that asks and can show it."""
    require(type(asked) is bool)
    if not asked or args["guest"]:
        return {}
    rows = db.execute(f"""SELECT kind,id,title,category,source FROM ({_ROWS}) x WHERE owner=:me AND NOT overview
                          ORDER BY updated DESC,kind,id""", dict(args, query="")).fetchall()
    shorts = {("doc", key) for key, start in db.execute(
        """SELECT id,substr(body,1,6000) FROM docs WHERE owner=? AND instr(substr(body,1,600),'youtube.com/shorts/')>0""",
        (args["me"],)) if "youtube.com/shorts/" in _link(start)}
    shorts |= {("job", key) for key, in db.execute(
        """SELECT j.id FROM jobs j LEFT JOIN job_media m ON m.job=j.id
           WHERE j.owner=:me AND CASE WHEN json_valid(j.payload) THEN json_extract(j.payload,'$.video') END IS NOT NULL
           AND (m.duration BETWEEN 1 AND :longest OR json_extract(j.payload,'$.video') IN
                (SELECT video FROM feed_items WHERE video<>'' AND instr(url,'youtube.com/shorts/')>0))""",
        dict(me=args["me"], longest=folding.SHORT_SECONDS))}
    return folding.marks(rows, shorts, folding.chosen(db, args["me"]))


def _finish(db, args, rows, marks=None):
    """Texts are read only for the rows that are sent."""
    items = []
    for row in rows:
        item = dict(row)
        item.pop("major", None)
        item.pop("minor", None)
        if item.pop("overview", 0):
            item["overview"] = True
        for name in ("shared", "read", "starred", "later"):
            item[name] = bool(item[name])
        if item["kind"] == "doc":
            text, since, size = db.execute("""SELECT substr(body,1,6000),COALESCE((SELECT since FROM doc_texts WHERE doc=docs.id),rev),
                                        length(CAST(body AS BLOB))+COALESCE((SELECT sum(length(a.body)) FROM assets a WHERE a.doc=docs.id),0)
                                        FROM docs WHERE id=?""", (item["id"],)).fetchone()
            item.update(link=_link(text), textRev=since, size=size)
        else:
            text, video, item["size"], seconds = db.execute("""SELECT substr(CASE WHEN has_text(summary) THEN summary ELSE transcript END,1,6000),
                                        CASE WHEN json_valid(payload) THEN json_extract(payload,'$.video') END,
                                        COALESCE(length(CAST(transcript AS BLOB)),0)+COALESCE(length(CAST(summary AS BLOB)),0),
                                        COALESCE((SELECT duration FROM job_media WHERE job=jobs.id AND duration>0),
                                                 (SELECT duration FROM job_podcast WHERE job=jobs.id AND duration>0))
                                        FROM jobs WHERE id=?""", (item["id"],)).fetchone()
            if item["category"] == "播客" and seconds:
                item["seconds"] = seconds
            item["link"] = f"https://www.youtube.com/watch?v={video}" if re.fullmatch(r"[A-Za-z0-9_-]{11}", str(video or "")) else ""
            place = db.execute("""SELECT t.track,t.number FROM meeting_talks t JOIN subscription_sources s ON s.id=t.source
                                  WHERE t.video=? AND s.owner=? ORDER BY s.name<>?,s.active DESC,s.rowid DESC LIMIT 1""",
                               (video or "", item["owner"], item["source"])).fetchone() if item["category"] == "会议" and item["owner"] == args["me"] else None
            if place:
                item.update(track=place["track"], number=place["number"])
        item["summary"] = _excerpt(text)
        item["notes"] = db.execute(f"SELECT {_NOTES} FROM (SELECT :row_kind kind,:row_id id) x",
                                   dict(me=args["me"], row_kind=item["kind"], row_id=item["id"])).fetchone()[0]
        # Tells another device that something changed, such as a remark, which nothing else here shows.
        state = db.execute("SELECT version FROM personal_state WHERE member=? AND kind=? AND resource=?",
                           (args["me"], item["kind"], item["id"])).fetchone()
        item["personal"] = state["version"] if state else 0
        if marks and (fold := marks.get((item["kind"], item["id"]))):
            item["fold"] = fold
        items.append(item)
    return items


def _name_key(title):
    """Orders names as a Chinese reader expects. The common characters of GB18030 stand in the order of their pinyin."""
    return title.strip().casefold()[:80].encode("gb18030", "replace").hex()


def _cursor(after, order):
    """Where the next page begins. The first order keeps the short form that older clients may still hold."""
    if not after:
        return None
    try:
        found = json.loads(after)
    except (ValueError, RecursionError):
        require(False)
    require(type(found) is list and len(found) == (4 if order else 3))
    major, minor, kind, key = found if order else (0, found[0], *found[1:])
    require(type(minor) is int and abs(minor) < 2**63 and kind in ("doc", "job") and isinstance(key, str) and len(key) <= 128)
    if order == "title":
        require(isinstance(major, str))
    else:
        require(type(major) is int and 0 <= major <= 1)
    if not order:
        require(minor >= 0)
        minor = -minor
    return major, minor, kind, key


def shelf(db, data, args):
    query, today, after = data.get("query", ""), data.get("today", 0), data.get("after", "")
    require(isinstance(query, str) and len(query) <= 500)
    require(type(today) is int and 0 <= today < 2**63)
    require(isinstance(after, str) and len(after) <= 1024)
    category, source = data.get("category", ""), data.get("source", "")
    owned, chosen, sort = data.get("owned", ""), data.get("list", ""), data.get("sort", "")
    require(category in ("", "none", *CATEGORIES) and isinstance(source, str) and len(source) <= 200)
    require(owned in ("", "mine", "others") and chosen in ("", *LISTS) and sort in SORTS)
    tag = data.get("tag", "")
    require(isinstance(tag, str) and len(tag) <= 64)
    require(not (chosen or sort or tag) or not args["guest"], 403, "read_only")
    order = sort or ("recent" if chosen == "recent" else "")
    cursor = _cursor(after, order)
    _prepare(db, args, query)
    # `part` opens one side of a source: what is not gathered, its short videos, or one column by its opening words.
    part = data.get("part", "")
    require(isinstance(part, str) and len(part) <= 210 and (part in ("", "main", "short") or part.startswith("column:")))
    require(not part or data.get("folded") is True)
    marks = _marks(db, args, data.get("folded", False))
    db.create_function("part_of", 2, lambda kind, key: "main" if (fold := marks.get((kind, key))) is None else
                       fold["kind"] if fold["kind"] == "short" else "column:" + fold["title"])
    args.update(today=today, category=category, source=source, owned=owned, tag=tag, part=part)
    args.update(zip(("major", "minor", "kind", "key"), cursor or ()))
    major, minor = _ORDER[order]
    rows = db.execute(f"""SELECT * FROM (SELECT x.*,{major} major,{minor} minor FROM ({_ROWS}) x) x WHERE updated>=:today
        AND {"(major,minor,kind,id)>(:major,:minor,:kind,:key)" if cursor else "1"}
        AND (:category='' OR category=CASE :category WHEN 'none' THEN '' ELSE :category END)
        AND (:source='' OR source=:source)
        AND (:owned='' OR (owner=:me)=(:owned='mine')) AND {_LIST[chosen]}
        AND (NOT overview OR {0 if chosen else 1} AND (:source<>'' OR :query<>'') OR {int(chosen in ("starred", "later", "notes", "recent"))})
        AND (:tag='' OR EXISTS (SELECT 1 FROM personal_state t,json_each(t.fields,'$.tags') e
             WHERE t.member=:me AND t.kind=x.kind AND t.resource=x.id AND e.value=:tag))
        AND (:part='' OR part_of(kind,id)=:part)
        ORDER BY major,minor,kind,id LIMIT 101""", args).fetchall()
    last = rows[99] if len(rows) > 100 else None
    begin = last and ([last["major"], last["minor"]] if order else [last["updated"]])
    return dict(items=_finish(db, args, rows[:100], marks),
                next=json.dumps([*begin, last["kind"], last["id"]], ensure_ascii=False) if last else None)


def _prepare(db, args, query=""):
    args["query"] = reading.normalized(query).strip(reading._EDGE).casefold()
    db.create_function("matches", 1, lambda text: args["query"] in reading.normalized(text).casefold())
    db.create_function("content_hash", 2, _content_hash)
    db.create_function("name_key", 1, _name_key)


def _series(rows):
    """The shows and conferences of the shelf, the one with the newest material first."""
    found = {}
    for row in rows:
        if row["category"] in ("播客", "会议") and row["source"]:
            entry = found.setdefault((row["category"], row["source"]), dict(count=0, updated=0))
            entry.update(count=entry["count"] + 1, updated=max(entry["updated"], row["updated"]))
    ordered = sorted(found.items(), key=lambda pair: (-pair[1]["updated"], pair[0]))
    return [dict(category=category, name=name, **entry) for (category, name), entry in ordered[:400]]


def _facets(db, data, args):
    require(set(data) <= {"folded"})
    _prepare(db, args)
    marks = _marks(db, args, data.get("folded", False))
    every = db.execute(f"""SELECT kind,id,category,source,updated,read,starred,later,owner=:me mine,({_NOTES})>0 notes,overview
                           FROM ({_ROWS}) x""", args).fetchall()
    rows = [row for row in every if not row["overview"]]
    # What is gathered into one line does not add to the unread numbers.
    loose = [row for row in rows if (row["kind"], row["id"]) not in marks]

    def count(name):
        totals = {}
        for row in rows:
            totals[row[name]] = totals.get(row[name], 0) + 1
        return totals
    kinds, sources = count("category"), count("source")
    result = dict(total=len(rows), mine=sum(row["mine"] for row in rows),
                  categories=[dict(name=name, count=kinds[name]) for name in (*CATEGORIES, "") if name in kinds],
                  sources=[dict(name=name, count=n) for name, n in
                           sorted(sources.items(), key=lambda pair: (-pair[1], pair[0])) if name][:200],
                  series=_series(rows))
    if not args["guest"]:
        for entry in result["categories"]:
            entry["unread"] = sum(row["category"] == entry["name"] and not row["read"] for row in loose)
        result["lists"] = dict(starred=sum(row["starred"] for row in every), later=sum(row["later"] for row in every),
                               unread=sum(not row["read"] for row in loose), notes=sum(row["notes"] for row in every))
    return result


def _points(db, item):
    """The first items of a list that the text itself holds. Nothing is made up for a text without one."""
    text, = db.execute("SELECT substr(body,1,6000) FROM docs WHERE id=?" if item["kind"] == "doc" else
                       "SELECT substr(CASE WHEN has_text(summary) THEN summary ELSE transcript END,1,6000) FROM jobs WHERE id=?",
                       (item["id"],)).fetchone()
    found = []
    for line in _prose(reading.normalized(text)).split("\n"):
        if re.fullmatch(r"\s*(?:[-*_]\s*){3,}", line):
            continue
        match = re.match(r" {0,3}(?:[-*+]|\d{1,2}[.)])\s+(?:\[[ xX]\]\s*)?(.+)", line)
        words = _excerpt(match[1]) if match else ""
        if words:
            found.append(words)
        if len(found) == 3:
            break
    return found


def _sources(db, data, args):
    """The sources the member's own materials came from, the one with the newest first."""
    require(not args["guest"], 403, "read_only")
    require(not data)
    _prepare(db, args)
    rows = db.execute(f"""SELECT kind,id,title,category,source,updated,read FROM ({_ROWS}) x
                          WHERE owner=:me AND source<>'' AND NOT overview ORDER BY updated DESC,kind,id""", args).fetchall()
    found = {}
    for row in rows:
        entry = found.setdefault(row["source"], dict(name=row["source"], category=row["category"], count=0, unread=0,
                                 updated=row["updated"], latest=dict(kind=row["kind"], id=row["id"], title=row["title"])))
        entry["count"] += 1
        entry["unread"] += not row["read"]
    return dict(items=list(found.values())[:SOURCES])


def _folds(db, data, args):
    """The sides of one source: how many short videos it has, and its columns, the largest first."""
    require(not args["guest"], 403, "read_only")
    require(set(data) == {"source"} and isinstance(data["source"], str) and 0 < len(data["source"]) <= 200)
    _prepare(db, args)
    marks = _marks(db, args, True)
    keys = db.execute(f"SELECT kind,id FROM ({_ROWS}) x WHERE owner=:me AND source=:source AND NOT overview",
                      dict(args, source=data["source"])).fetchall()
    short, main, found = 0, 0, {}
    for row in keys:
        fold = marks.get((row["kind"], row["id"]))
        if fold is None:
            main += 1
        elif fold["kind"] == "short":
            short += 1
        else:
            found.setdefault(fold["title"], dict(fold, count=0))["count"] += 1
    return dict(main=main, short=short, columns=sorted(found.values(), key=lambda entry: (-entry["count"], entry["title"])))


def _brief(db, data, args):
    """Today's unread materials, taking turns between sources so that one busy feed cannot fill the brief."""
    require(set(data) == {"today"} and type(data["today"]) is int and 0 < data["today"] < 2**63)
    _prepare(db, args)
    args["today"] = data["today"]
    rows = db.execute(f"SELECT * FROM ({_ROWS}) x WHERE updated>=:today AND NOT overview ORDER BY updated DESC,kind,id", args).fetchall()
    fresh = [row for row in rows if row["category"] not in ("简报", "报告")]
    unread = [row for row in fresh if not row["read"]]
    turns, seen = [], {}
    for row in unread:
        group = (row["category"], row["source"], row["owner"])
        seen[group] = seen.get(group, 0) + 1
        turns.append((seen[group], row))
    chosen = [row for _, row in sorted(turns, key=lambda pair: pair[0])[:BRIEF_ITEMS]]
    edition = next((row for row in rows if row["category"] == "简报" and row["owner"] == args["me"]), None)
    items = _finish(db, args, chosen)
    for item in items:
        item["points"] = _points(db, item)
    return dict(today=data["today"], total=len(fresh), unread=len(unread), items=items,
                edition=_finish(db, args, [edition])[0] if edition else None)


class _Taste:
    """What the member did with the materials of one source or category. No model is asked."""
    def __init__(self):
        self.count = self.marks = self.stars = self.read = self.opened = 0

    def add(self, row):
        self.count += 1
        self.marks += min(5, row["notes"])
        self.stars += row["starred"]
        self.read += row["read"]
        self.opened = max(self.opened, row["opened"])

    @property
    def worth(self):
        # With few materials one more or less says little.
        return (self.marks + 3 * self.stars + 2 * self.read) / (self.count + 4)


def _choose(rows, passed, now):
    """Two of what the member likes and one of what was hardly read of late, the same rule as in the phone apps."""
    def group(row):
        return (row["owner"], row["source"]) if row["source"] else (row["owner"], "/", row["category"])

    def is_gift(row):
        return not row["mine"] and now - row["updated"] < GIFT_DAYS * 86_400
    sources, categories = {}, {}
    for row in rows:
        sources.setdefault(group(row), _Taste()).add(row)
        categories.setdefault(row["category"], _Taste()).add(row)

    def worth(row):
        return is_gift(row) + sources[group(row)].worth + categories[row["category"]].worth / 2

    def reason(row):
        taste = sources[group(row)]
        for known, words in ((is_gift(row), "最近分享给你"), (taste.marks, "在这个来源划过线"), (taste.stars, "给这个来源加过星标"),
                             (taste.read, "常读这个来源"), (worth(row), "常读这个分类")):
            if known:
                return words
        return "最近更新"
    ready = sorted((row for row in rows if not row["read"] and row["category"] != "随手记" and (row["kind"], row["id"]) not in passed),
                   key=lambda row: (-worth(row), -row["updated"], row["kind"], row["id"]))
    # One of each source, as long as there are enough of them.
    seen, first, more = set(), [], []
    for row in ready:
        (more if group(row) in seen else first).append(row)
        seen.add(group(row))
    chosen = (first + more)[:PICKS - 1]
    result = [(row, reason(row)) for row in chosen]
    known = {group(row) for row in chosen}
    rest = [row for row in ready if row not in chosen]
    if rest:
        last = min(rest, key=lambda row: (group(row) in known, sources[group(row)].opened, -row["updated"], row["kind"], row["id"]))
        result.append((last, reason(last) if group(last) in known else
                       "最近很少读这个来源" if sources[group(last)].opened else "还没有读过这个来源"))
    return result


def _resumed(db, args, rows):
    """The material that was left last, unless it was finished, and how much of it was read."""
    for row in sorted((row for row in rows if row["opened"] and not row["read"]), key=lambda row: -row["opened"])[:20]:
        text = db.execute("SELECT body,'' summary FROM docs WHERE id=?" if row["kind"] == "doc" else
                          "SELECT transcript body,summary FROM jobs WHERE id=?", (row["id"],)).fetchone()
        body, summary = reading.normalized(text["body"]), reading.normalized(text["summary"])
        saved = db.execute("SELECT state FROM reading_state WHERE member=? AND kind=? AND resource=? AND content=?",
                           (args["me"], row["kind"], row["id"], reading.content_key(body, summary))).fetchone()
        state = json.loads(saved["state"]) if saved else {}
        if not state.get("paragraph"):
            continue
        # The reader shows the summary above the text.
        above, below = len(reading.paragraphs(summary)), len(reading.paragraphs(body))
        done = state["paragraph"] + 1 + (above if state["section"] == "body" else 0)
        return row, min(1, done / max(1, above + below))
    return None


def _home(db, data, args):
    """What the first pages show besides the list: where the member left off, what was opened last, and three to read next."""
    require(not args["guest"], 403, "read_only")
    require(set(data) <= {"passed", "folded"})
    passed = data.get("passed", [])
    require(type(passed) is list and len(passed) <= 1000)
    for item in passed:
        require(type(item) is dict and set(item) == {"kind", "id"} and item["kind"] in ("doc", "job")
                and isinstance(item["id"], str) and 0 < len(item["id"]) <= 128)
    _prepare(db, args)
    rows = db.execute(f"""SELECT x.*,owner=:me mine,({_NOTES}) notes,{_OPENED} opened FROM ({_ROWS}) x WHERE NOT overview""", args).fetchall()
    marks = _marks(db, args, data.get("folded", False))
    left = _resumed(db, args, rows)
    without = {(item["kind"], item["id"]) for item in passed} | ({(left[0]["kind"], left[0]["id"])} if left else set())
    chosen = _choose([row for row in rows if row["category"] not in ("简报", "报告") and (row["kind"], row["id"]) not in marks],
                     without, args["now"])

    def finish(row):
        item, = _finish(db, args, [{name: row[name] for name in row.keys() if name not in ("mine", "opened")}])
        return item
    return dict(picks=[dict(finish(row), reason=reason) for row, reason in chosen],
                recent=[finish(row) for row in sorted((row for row in rows if row["opened"]), key=lambda row: -row["opened"])[:OPENED]],
                resume=dict(finish(left[0]), progress=round(left[1], 3)) if left else None)


# Words that say nothing about a subject.
_COMMON = frozenset("""a able about above across actually after again against ago all almost alone along already also although always am among
 an and another any anyone anything are around as ask at available away back based be became because become been before began behind being below
 best better between big both but by call called came can cannot case change come could day days did different do does doing done down during
 each early easy either else end enough especially even ever every everyone everything example far few find first five following for found four
 from full further gave general get getting give given go goes going good got great had half hard has have having he help her here high him his
 how however if important in include including inside instead into is it its itself just keep kind know known large last late later least less let
 like likely little long longer look looking lot low made main make makes making many may maybe me mean means might more most much multiple must my
 near need needs never new next no nor not nothing now number of off often old on once one only onto open or other others our out outside over own
 part people per perhaps place point possible put quite rather read real really recent right run said same say says second see seem seems seen
 set several she should show shows simple simply since six small so some someone something sometimes soon start still such take taken takes ten
 than that the their them themselves then there therefore these they thing things think this those though three through thus time times to today
 together too took top toward towards try trying turn two under until up upon us use used useful using usually various version very via want wants
 was way ways we week weeks well went were what whatever when where whether which while who whole whose why will with within without work works
 would year years yes yet you your yours don doesn didn isn aren wasn weren won wouldn couldn shouldn hasn haven hadn ain
 article episode podcast interview review newsletter conversation daily weekly""".split())
_EMPTY = re.compile("|".join("""我们 你们 他们 它们 自己 大家 可以 一个 一些 一种 一样 一直 这个 这些 这种 这样 这里 那个 那些 那样
 什么 怎么 怎样 如何 为何 为什么 因为 所以 但是 不过 而且 或者 以及 如果 虽然 然后 还是 只是 就是 不是 没有 已经 正在 开始 通过 进行 需要 可能 应该 非常
 比较 更多 很多 其他 其中 之后 之前 时候 今天 昨天 今年 去年 目前 现在 最近 关于 对于 由于 问题 认为 表示 使用 提到 内容 文章 第一 第二 第三 是否
 公司 市场 增长 下降 公布 发布 超过 影响 预期 报告 持续 提高 提升 达到 继续 成为 出现 带来 包括 主要 重要 不同 相关 情况 方面 方式 工作 发展
 未来 时间 部分 其实 觉得 知道 看到 一次 两个 三个 每天 每年 几个 同时 之间 左右 以上 以下 以来 仍然 不会 不能 不要 只有 只要 还有 除了 为了 根据 作为 目的 了解 存在 建议 记录""".split())
    + "|[的了是在也都就着吗呢吧这那]")
_ADDRESS = re.compile(r"(?:https?://|www\.)[^\s<>()\u3000-\u9fff]+|data:[^\s<>()]+")
# Words of letters, and runs of Chinese characters. Japanese syllables are left out, because nothing separates words there.
_WORDS = re.compile(r"[^\W\d_\u3040-\u30ff\u3400-\u9fff](?:[^\W_\u3040-\u30ff\u3400-\u9fff]|[.+#-])+|[\u3400-\u9fff]{2,}")


def _is_chinese(word):
    return "\u3400" <= word[0] <= "\u9fff"


def _latin(text):
    return {word for word in (found.rstrip(".-") for found in _WORDS.findall(text) if not _is_chinese(found))
            if len(word) > 2 and word not in _COMMON}


def _pieces(text):
    """The runs of Chinese characters. They are split into pairs, because Chinese has no spaces to split at."""
    return [found for found in _WORDS.findall(text) if _is_chinese(found)]


def _terms(text):
    return dict.fromkeys([*sorted(_latin(text)), *(run[i:i + 2] for run in _pieces(text) for i in range(len(run) - 1))])


def _shared_words(text, other, latin):
    """The longest pieces of this text that the other one has too."""
    words = sorted(_latin(text) & latin)
    for run in _pieces(text):
        start = 0
        while start < len(run) - 1:
            end = start + 2
            while end <= len(run) and run[start:end] in other:
                end += 1
            if end - 1 - start > 1:
                words.append(re.sub("^[的了]+(?=..)|[的了吗呢吧]+$", "", run[start:end - 1]) if end - 1 - start > 2 else run[start:end - 1])
            start = max(end - 1, start + 1)
    return words


def _openings(db, data, args):
    """This material and the newest others that the reader can see, each with its first words."""
    require(set(data) == {"kind", "id"} and data["kind"] in ("doc", "job") and isinstance(data["id"], str))
    _prepare(db, args)
    args.update(focus_kind=data["kind"], focus_id=data["id"])

    def read(rows):
        return [dict(row) for row in db.execute(f"""SELECT y.*,CASE y.kind WHEN 'doc' THEN (SELECT substr(body,1,6000) FROM docs WHERE id=y.id)
            ELSE (SELECT substr(CASE WHEN has_text(summary) THEN summary ELSE transcript END,1,6000) FROM jobs WHERE id=y.id) END text
            FROM (SELECT * FROM ({_ROWS}) x WHERE {rows}) y""", args)]
    focus = read("kind=:focus_kind AND id=:focus_id")
    require(focus, 404, "not_found")
    return args["me"], focus[0], read(f"""NOT (kind=:focus_kind AND id=:focus_id) AND category NOT IN ('简报','报告')
                              AND NOT overview ORDER BY updated DESC,kind,id LIMIT {COMPARED}""")


def _tells(word, heading, title):
    """Whether a word from one of the titles, which the other material has too, names a subject."""
    if not _is_chinese(word):
        return True
    left = len(_EMPTY.sub("", word))
    # A short word is often chance, unless both are named after it.
    return left > 0 and (left > 1 and len(word) > 2 or word in heading and word in title)


def related(focus, others):
    """Materials about the same things, by the words they share. No model reads them.

    A word counts when it is in one of the two titles. What only the texts share may be the greeting of a show.
    Comparing takes a while on a full shelf, so it happens after the transaction."""
    heading = focus["title"].casefold()
    own = heading + "\n" + _ADDRESS.sub(" ", _excerpt(focus["text"], 500)).casefold()
    own_latin, title = _latin(own), _terms(heading)
    names = "\n".join(row["title"] for row in others).casefold()
    terms = [term for term in _terms(own) if (term in title or term in names) and _EMPTY.sub("", term)][:300]
    chinese = [term for term in terms if _is_chinese(term)]
    known, compared = dict.fromkeys(terms, 0), []
    for row in others:
        text = row["text"]
        # Only a header or a picture in the text can push the first words further down.
        if not text.startswith(("---", "\ufeff---")) and "data:" not in text[:2000]:
            text = text[:2000]
        text = re.sub(r"\A\ufeff?---\n.*?\n---\n", "", reading.normalized(text), flags=re.S)
        text = (row["title"] + "\n" + _ADDRESS.sub(" ", text)[:2000]).casefold()
        latin = _latin(text)
        hits = [term for term in chinese if term in text] + [term for term in latin if term in known]
        for term in hits:
            known[term] += 1
        compared.append((row, text, latin, hits))
    # What much of the shelf says is no sign of a common subject. A word of the title may be more frequent.
    rare = {term: (2 if term in title else 1) * math.log(1 + len(others) / count) for term, count in known.items()
            if 0 < count <= max(8, len(others) // (3 if term in title else 10))}
    found = []
    for row, text, latin, hits in compared:
        if not any(term in rare for term in hits):
            continue
        name = row["title"].casefold()
        weight = {}
        for word in dict.fromkeys(_shared_words(heading, text, latin) + _shared_words(name, own, own_latin)):
            if _tells(word, heading, name):
                value = sum(value for term, value in rare.items() if (term in word if _is_chinese(word) else term == word))
                if value:
                    weight[word] = value
        # A piece of a longer shared word says nothing more.
        words = sorted((word for word in weight if not any(word != other and word in other for other in weight)), key=lambda word: -weight[word])
        if words:
            found.append((sum(weight[word] for word in words), row, words))
    found.sort(key=lambda entry: -entry[0])
    items = []
    for _, row, words in found[:RELATED]:
        item = dict(row, summary=_excerpt(row["text"]), words=[word if len(word) <= 24 else word[:24] + "…" for word in words[:2]])
        del item["text"]
        items.append(dict(item, **{name: bool(item[name]) for name in ("shared", "read", "starred", "later")}))
    return dict(items=items)


def call(db, op, data, args):
    from . import lookback
    if op in lookback.OPERATIONS:
        return lookback.call(db, op, data, args)
    if op == "related":
        return _openings(db, data, args)
    if op == "mark_read":
        return mark_read(db, data, args)
    if op == "home":
        return _home(db, data, args)
    if op == "sources":
        return _sources(db, data, args)
    if op == "folds":
        return _folds(db, data, args)
    if op == "label":
        return relabel(db, data, args)
    return _facets(db, data, args) if op == "shelf_facets" else _brief(db, data, args)
