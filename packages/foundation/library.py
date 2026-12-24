"""What a phone needs around the shelf: labels, collected lists, counts and today's brief. No model runs here."""
import json
import math
import re

from . import reading
from .workspace import require

OPERATIONS = ("shelf_facets", "brief", "label", "related")
CATEGORIES = ("播客", "会议", "信息", "论文", "剪藏", "简报", "随手记", "报告")
LISTS = ("starred", "later", "unread", "notes")
BRIEF_ITEMS = 3
EXCERPT = 160
RELATED = 5           # materials named beside an article
COMPARED = 1000       # the newest ones that are looked at for it

SCHEMA = """
CREATE TABLE IF NOT EXISTS material_labels(
    kind TEXT NOT NULL CHECK(kind IN ('doc','job')), id TEXT NOT NULL,
    category TEXT NOT NULL, source TEXT NOT NULL, PRIMARY KEY(kind,id));
"""

# Only the owner sees where a material came from. A subscription name can be private.
_ROWS = f"""
 SELECT x.kind,x.id,x.title,x.rev,x.updated,x.owner,x.shared,
  COALESCE(NULLIF(l.category,''),CASE x.kind WHEN 'job' THEN '播客' ELSE '' END) category,
  CASE WHEN x.owner=:me THEN COALESCE(l.source,'') ELSE '' END source,
  COALESCE(json_extract(p.fields,'$.read'),0) read,
  COALESCE(json_extract(p.fields,'$.starred'),0) starred,
  COALESCE(json_extract(p.fields,'$.later'),0) later
 FROM (
  SELECT {reading._DOC_FIELDS},d.owner,(d.team OR EXISTS(
   SELECT 1 FROM grants g WHERE g.doc=d.id AND g.expires>:now)) shared
  {reading._DOC} AND (:query='' OR matches(d.title) OR matches(d.body))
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
_LIST = {
    "": "1",
    "starred": "starred",
    "later": "later",
    "unread": "NOT read",
    "notes": f"({_NOTES})>0",
}


# One-off clips have no subscription to name.
_FEEDS = """(SELECT id,owner,name,0 single,CASE kind WHEN 'podcast' THEN '播客' ELSE '信息' END category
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
        SELECT 'job',j.id,'播客',s.name
        FROM (SELECT id,owner,CASE WHEN json_valid(payload) THEN json_extract(payload,'$.video') END video
              FROM jobs WHERE (request LIKE 'feed-%' OR request LIKE 'auto-%')
               AND NOT EXISTS (SELECT 1 FROM material_labels WHERE kind='job' AND id=jobs.id)) j
        JOIN feed_items i ON i.id='yt:'||j.video JOIN {_FEEDS} s ON s.id=i.source AND s.owner=j.owner
        ORDER BY s.single,s.name
    """)


def label_feed(db, kind, key, source):
    """A subscription knows its own category and name, so nothing is guessed from the title."""
    db.execute(f"""INSERT OR IGNORE INTO material_labels
                   SELECT ?,?,CASE ? WHEN 'job' THEN '播客' ELSE s.category END,s.name FROM {_FEEDS} s WHERE s.id=?""",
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
                lists=enabled and role != "guest", brief=enabled, related=enabled, series=enabled)


def _content_hash(body, summary):
    return reading.content_key(reading.normalized(body), reading.normalized(summary))


def _excerpt(text, limit=EXCERPT):
    """The first words a reader would see: no front matter, headings, pictures, quote marks or link addresses."""
    text = reading.normalized(text)
    text = re.sub(r"\A\ufeff?---\n.*?\n---\n", "", text, flags=re.S)
    text = re.sub(r"^ {0,3}(```|~~~).*?(?:^ {0,3}\1[`~]*[ \t]*$|\Z)", "", text, flags=re.S | re.M)
    text = re.sub(r"!\[\[[^\]\n]{0,300}\]\]|!\[[^\]]{0,300}\]\([^)]*\)", "", text)
    text = re.sub(r"\[\[(?:[^\]|\n]{0,300}\|)?([^\]|\n]{0,300})\]\]", r"\1", text)
    text = re.sub(r"\[([^\]]*)\]\([^)]*\)", r"\1", text)
    lines = []
    for line in text.split("\n"):
        line = re.sub(r"^\s*(?:>\s*|[-*+]\s+|\d+\.\s+)*", "", line)
        if re.match(r"#{1,6}\s|\|", line) or re.fullmatch(r"(?:链接|来源|url|URL)[:：]\s*\S+\s*|[-*_\s]*", line):
            continue
        lines.append(re.sub(r"[*`]+|==|~~", "", line))
        if sum(map(len, lines)) > limit:
            break
    words = " ".join(" ".join(lines).split())
    return words if len(words) <= limit else words[:limit - 1].rstrip() + "…"


def _finish(db, args, rows):
    """Texts are read only for the rows that are sent."""
    items = []
    for row in rows:
        item = dict(row)
        for name in ("shared", "read", "starred", "later"):
            item[name] = bool(item[name])
        if item["kind"] == "doc":
            text = db.execute("SELECT substr(body,1,6000) FROM docs WHERE id=?", (item["id"],)).fetchone()[0]
        else:
            text = db.execute("""SELECT substr(CASE WHEN has_text(summary) THEN summary ELSE transcript END,1,6000)
                                 FROM jobs WHERE id=?""", (item["id"],)).fetchone()[0]
        item["summary"] = _excerpt(text)
        item["notes"] = db.execute(f"SELECT {_NOTES} FROM (SELECT :row_kind kind,:row_id id) x",
                                   dict(me=args["me"], row_kind=item["kind"], row_id=item["id"])).fetchone()[0]
        items.append(item)
    return items


def shelf(db, data, args):
    query, today, after = data.get("query", ""), data.get("today", 0), data.get("after", "")
    require(isinstance(query, str) and len(query) <= 500)
    require(type(today) is int and 0 <= today < 2**63)
    require(isinstance(after, str) and len(after) <= 1024)
    category, source = data.get("category", ""), data.get("source", "")
    owned, chosen = data.get("owned", ""), data.get("list", "")
    require(category in ("", "none", *CATEGORIES) and isinstance(source, str) and len(source) <= 200)
    require(owned in ("", "mine", "others") and chosen in ("", *LISTS))
    require(not chosen or not args["guest"], 403, "read_only")
    cursor = [2**63-1, "", ""]
    if after:
        try:
            cursor = json.loads(after)
        except (ValueError, RecursionError):
            require(False)
        require(type(cursor) is list and len(cursor) == 3 and type(cursor[0]) is int
                and 0 <= cursor[0] < 2**63 and cursor[1] in ("doc", "job")
                and isinstance(cursor[2], str) and len(cursor[2]) <= 128)
    _prepare(db, args, query)
    args.update(today=today, stamp=cursor[0], kind=cursor[1], key=cursor[2], category=category,
                source=source, owned=owned)
    rows = db.execute(f"""SELECT * FROM ({_ROWS}) x WHERE updated>=:today
        AND (updated<:stamp OR (updated=:stamp AND (kind,id)>(:kind,:key)))
        AND (:category='' OR category=CASE :category WHEN 'none' THEN '' ELSE :category END)
        AND (:source='' OR source=:source)
        AND (:owned='' OR (owner=:me)=(:owned='mine')) AND {_LIST[chosen]}
        ORDER BY updated DESC,kind,id LIMIT 101""", args).fetchall()
    last = rows[99] if len(rows) > 100 else None
    return dict(items=_finish(db, args, rows[:100]),
                next=json.dumps([last["updated"], last["kind"], last["id"]], ensure_ascii=False) if last else None)


def _prepare(db, args, query=""):
    args["query"] = reading.normalized(query).strip(reading._EDGE).casefold()
    db.create_function("matches", 1, lambda text: args["query"] in reading.normalized(text).casefold())
    db.create_function("content_hash", 2, _content_hash)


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
    require(not data)
    _prepare(db, args)
    rows = db.execute(f"""SELECT category,source,updated,read,starred,later,owner=:me mine,({_NOTES})>0 notes
                          FROM ({_ROWS}) x""", args).fetchall()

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
        result["lists"] = dict(starred=sum(row["starred"] for row in rows), later=sum(row["later"] for row in rows),
                               unread=sum(not row["read"] for row in rows), notes=sum(row["notes"] for row in rows))
    return result


def _brief(db, data, args):
    """Today's unread materials, taking turns between sources so that one busy feed cannot fill the brief."""
    require(set(data) == {"today"} and type(data["today"]) is int and 0 < data["today"] < 2**63)
    _prepare(db, args)
    args["today"] = data["today"]
    rows = db.execute(f"SELECT * FROM ({_ROWS}) x WHERE updated>=:today ORDER BY updated DESC,kind,id", args).fetchall()
    fresh = [row for row in rows if row["category"] not in ("简报", "报告")]
    unread = [row for row in fresh if not row["read"]]
    turns, seen = [], {}
    for row in unread:
        group = (row["category"], row["source"], row["owner"])
        seen[group] = seen.get(group, 0) + 1
        turns.append((seen[group], row))
    chosen = [row for _, row in sorted(turns, key=lambda pair: pair[0])[:BRIEF_ITEMS]]
    edition = next((row for row in rows if row["category"] == "简报" and row["owner"] == args["me"]), None)
    return dict(today=data["today"], total=len(fresh), unread=len(unread), items=_finish(db, args, chosen),
                edition=_finish(db, args, [edition])[0] if edition else None)


# Words that say nothing about a subject.
_COMMON = frozenset("""the and for with from that this are was were not you your our how why what when who will can has have had but its
 into over about more than they their there then them his her she him all one two new out now get use using via per
 podcast episode part http https www com""".split())
_WORDS = re.compile(r"[a-z][a-z0-9.+#-]{2,}|[\u3400-\u9fff]{2,}")


def _terms(text):
    """Latin words, and pairs of neighbouring Chinese characters, because Chinese has no spaces to split at."""
    found = {}
    for word in _WORDS.findall(text):
        word = word.rstrip(".-+") if word[0] < "\u3400" else word
        if word[0] >= "\u3400":
            for index in range(len(word) - 1):
                found.setdefault(word[index:index + 2])
        elif len(word) > 2 and word not in _COMMON:
            found.setdefault(word)
    return found


def _shared_words(text, other):
    """The longest pieces of this text that the other one has too."""
    pieces = []
    for word in _WORDS.findall(text):
        if word[0] < "\u3400":
            word = word.rstrip(".-+")
            pieces += [word] if word not in _COMMON and len(word) > 2 and word in other else []
            continue
        start = 0
        while start < len(word) - 1:
            end = start + 2
            while end <= len(word) and word[start:end] in other:
                end += 1
            if end - 1 - start > 1:
                pieces.append(word[start:end - 1])
            start = max(end - 1, start + 1)
    return sorted(dict.fromkeys(pieces), key=len, reverse=True)


def _related(db, data, args):
    """Materials about the same things, by the words they share. No model reads them."""
    require(set(data) == {"kind", "id"} and data["kind"] in ("doc", "job") and isinstance(data["id"], str))
    _prepare(db, args)
    rows = db.execute(f"SELECT * FROM ({_ROWS}) x ORDER BY updated DESC,kind,id", args).fetchall()
    focus = next((row for row in rows if (row["kind"], row["id"]) == (data["kind"], data["id"])), None)
    require(focus, 404, "not_found")

    def opening(row):
        text = db.execute("SELECT substr(body,1,2000) FROM docs WHERE id=?" if row["kind"] == "doc" else
                          "SELECT substr(CASE WHEN has_text(summary) THEN summary ELSE transcript END,1,2000) FROM jobs WHERE id=?",
                          (row["id"],)).fetchone()[0]
        return " ".join(row["title"].split()).casefold(), text
    heading, text = opening(focus)
    title = _terms(heading)
    own = heading + "\n" + _excerpt(text, 500).casefold()
    terms = list(_terms(own))[:160]   # those of the title come first
    others, known = [], dict.fromkeys(terms, 0)
    for row in rows[:COMPARED]:
        if row is focus or row["category"] in ("简报", "报告"):
            continue
        text = "\n".join(opening(row)).casefold()
        hits = [term for term in terms if term in text]
        for term in hits:
            known[term] += 1
        others.append((row, text, hits))
    # What a tenth of the shelf says is no sign of a common subject.
    rare = {term: (2 if term in title else 1) * math.log(1 + len(others) / count) for term, count in known.items()
            if 0 < count <= max(3, len(others) // 10)}
    ranked = sorted(((sum(rare.get(term, 0) for term in hits), row, text) for row, text, hits in others), key=lambda entry: -entry[0])
    chosen = []
    for score, row, text in ranked[:100]:
        if not score or len(chosen) == RELATED:
            break
        words = [word for word in _shared_words(own, text) if any(term in word for term in rare)]
        # One pair of characters is often chance. One longer word, or two different ones, is not.
        if words and (len(words) > 1 or len(words[0]) > 2):
            chosen.append((score, row, words[:2]))
    items = _finish(db, args, [row for _, row, _ in chosen])
    return dict(items=[dict(item, words=words) for item, (_, _, words) in zip(items, chosen)])


def call(db, op, data, args):
    if op == "related":
        return _related(db, data, args)
    if op == "label":
        return relabel(db, data, args)
    return _facets(db, data, args) if op == "shelf_facets" else _brief(db, data, args)
