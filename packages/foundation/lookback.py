"""复盘: what a member read, marked and tagged, and which paragraphs may answer a question. No model is asked."""
import json
import random
import re
import unicodedata

from . import continuity, exact_marks, library, reading
from .workspace import require

OPERATIONS = ("look_back", "noted", "topics", "topic_merge", "topic_restore", "review_find")
KINDS = ("技术", "机构", "商业")
WEEK = 7 * 86_400
FRESH = 30 * 86_400
COMMON = 6            # topics named beside the page
QUOTES = 20           # earlier highlights sent at once
PAGE = 20             # materials with notes on one page
SEARCHED = 2000       # the newest own materials that a question is compared with
TEXT = 60_000_000     # characters of them
FOUND = 6             # materials found for one question
PARAGRAPHS = 4        # paragraphs of one of them
PICKED = 20           # what one review holds
QUOTED = 50_000       # characters of all of them, below the limit for one request to a model
SCOPES = ("", "recent", "noted")

_TAGS = """COALESCE((SELECT json_extract(p.fields,'$.tags') FROM personal_state p
 WHERE p.member=:me AND p.kind=x.kind AND p.resource=x.id),'[]')"""
_REMARK = """COALESCE((SELECT json_extract(p.fields,'$.remark') FROM personal_state p
 WHERE p.member=:me AND p.kind=x.kind AND p.resource=x.id),'')"""
# Marks on whole paragraphs carry no time of their own, so the last visit stands in for it.
_MARKED = f"""COALESCE((SELECT max(e.updated) FROM exact_marks e WHERE e.member=:me AND e.kind=x.kind AND e.resource=x.id),{library._OPENED})"""


def _rows(db, args, where="1"):
    """Every material that the member may see now, with the tags and the notes on it."""
    library._prepare(db, args)
    return [dict(row, tags=json.loads(row["tags"])) for row in db.execute(
        f"""SELECT * FROM (SELECT x.*,{_TAGS} tags,trim({_REMARK}) remark,({library._NOTES}) notes,{library._OPENED} opened,{_MARKED} marked
            FROM ({library._ROWS}) x) x WHERE {where} ORDER BY updated DESC,kind,id""", args)]


def _marks(db, me, item):
    """The highlights in the order of the text. `item` is the material with its present text."""
    texts = {section: reading.paragraphs(item[section]) for section in ("summary", "body")}
    saved = db.execute("SELECT state FROM reading_state WHERE member=? AND kind=? AND resource=? AND content=?",
                       (me, item["kind"], item["id"], reading.content_key(item["body"], item["summary"]))).fetchone()
    found = [dict(section=mark["section"], paragraph=mark["paragraph"], quote=texts[mark["section"]][mark["paragraph"]], note=mark["note"], at=0)
             for mark in (json.loads(saved["state"])["marks"] if saved else []) if mark["paragraph"] < len(texts[mark["section"]])]
    for key, mark in exact_marks.load(db, me, item).items():
        # Without its words a mark can still hold a note.
        if mark.get("quote") or mark["note"]:
            found.append(dict(id=key, section=mark["section"], quote=mark.get("quote", ""), note=mark["note"], at=mark["updatedAt"],
                              **{name: mark[name] for name in ("paragraph", "start") if name in mark}))
    return sorted(found, key=lambda mark: (mark["section"] == "body", mark.get("paragraph", 1 << 40), mark.get("start", 0)))


def _material(db, args, row):
    return reading.material(db, args, dict(kind=row["kind"], id=row["id"]))


def _named(row):
    return {name: row[name] for name in ("kind", "id", "title", "category", "source", "updated")}


def _ranked(counts):
    return [dict(name=name, count=count) for name, count in sorted(counts.items(), key=lambda pair: (-pair[1], pair[0]))]


def _look_back(db, data, args):
    require(set(data) == set())
    now, rows = args["now"], _rows(db, args)
    late = {(row["kind"], row["resource"]): row["n"] for row in db.execute(
        "SELECT kind,resource,count(*) n FROM exact_marks WHERE member=:me AND updated>=:since GROUP BY kind,resource", dict(args, since=now - WEEK))}
    marks, week = {}, {}
    for row in rows:
        for tag in row["tags"]:
            marks[tag] = marks.get(tag, 0) + row["notes"]
            week[tag] = week.get(tag, 0) + late.get((row["kind"], row["id"]), 0)
    marked = sum(late.get((row["kind"], row["id"]), 0) for row in rows)
    first = next(iter(_ranked({tag: count for tag, count in week.items() if count})), None)
    # Another order every day, the same during the day. Texts are read only for what is shown.
    noted = sorted((row for row in rows if row["notes"]), key=lambda row: (row["kind"], row["id"]))
    random.Random(now // 86_400).shuffle(noted)
    quotes = []
    for row in noted[:QUOTES]:
        found = [mark for mark in _marks(db, args["me"], _material(db, args, row)) if mark["quote"] and "paragraph" in mark]
        quotes += [dict(_named(row), **mark) for mark in random.Random(now // 86_400).sample(found, min(2, len(found)))]
    # What was marked a moment ago needs no reminder.
    quotes.sort(key=lambda mark: mark["at"] >= now - WEEK)
    return dict(read=sum(row["opened"] >= now - WEEK for row in rows), marked=marked,
                # Fewer say nothing about what somebody cares for.
                top=first if marked >= 4 else None, common=_ranked({tag: count for tag, count in marks.items() if count})[:COMMON],
                quotes=quotes[:QUOTES], topics=len({tag for row in rows for tag in row["tags"]}))


def _noted(db, data, args):
    require(set(data) <= {"after", "tag", "remarked"})
    after, tag, remarked = data.get("after"), data.get("tag", ""), data.get("remarked", False)
    require(isinstance(tag, str) and len(tag) <= 64 and type(remarked) is bool)
    require(after is None or type(after) is list and len(after) == 3 and type(after[0]) is int and all(isinstance(part, str) for part in after[1:]))
    # Under a topic stand the highlights. A remark alone has none.
    rows = [row for row in _rows(db, args, "notes>0" if tag else "notes>0 OR remark!=''") if not tag or tag in row["tags"]]
    totals = dict(articles=len(rows), marks=sum(row["notes"] for row in rows))
    order = lambda row: (-row["marked"], row["kind"], row["id"])
    rows = sorted((row for row in rows if after is None or order(row) > (-after[0], *after[1:])), key=order)
    items, last = [], None
    for number, row in enumerate(rows):
        # So many texts at most are read for one page, even when hardly any of them has a note.
        if len(items) == PAGE or number == 5 * PAGE:
            return dict(totals, items=items, next=last)
        last = [row["marked"], row["kind"], row["id"]]
        marks = _marks(db, args["me"], _material(db, args, row)) if row["notes"] else []
        if remarked:
            marks = [mark for mark in marks if mark["note"].strip()]
        if marks or row["remark"]:
            items.append(dict(_named(row), remark="" if tag else row["remark"], marks=marks))
    return dict(totals, items=items, next=None)


# ---- Topics

_ENDS = ("技术", "行业", "产业", "领域", "公司", "系统")


def _folded(name):
    """Neither case nor width nor marks between the letters make another topic."""
    return "".join(letter for letter in unicodedata.normalize("NFKC", name).lower() if letter.isalnum()) or name


def alike(topics, apart):
    """Pairs of tags that perhaps mean the same, the one with more materials first. The same rule as in the phone apps."""
    pairs, groups, place = {}, {}, {topic["name"]: n for n, topic in enumerate(topics)}

    def add(one, other):
        one, other = sorted((one, other), key=lambda topic: place[topic["name"]])
        if "\n".join(sorted((one["name"], other["name"]))) not in apart:
            pairs[one["name"], other["name"]] = one["count"] + other["count"]
    for topic in topics:
        groups.setdefault(_folded(topic["name"]), []).append(topic)
    for same in groups.values():
        for other in same[1:]:
            add(same[0], other)
    # 「储能」 and 「储能技术」.
    for topic in topics:
        name = _folded(topic["name"])
        for end in _ENDS:
            if len(name) > len(end) + 1 and name.endswith(end) and name[:-len(end)] in groups:
                add(topic, groups[name[:-len(end)]][0])
    return [dict(one=one, other=other) for (one, other), _ in sorted(pairs.items(), key=lambda pair: -pair[1])]


def _choices(db, me):
    row = db.execute("SELECT fields FROM personal_state WHERE member=? AND kind='preferences' AND resource=''", (me,)).fetchone()
    return (json.loads(row["fields"]) if row else {}).get("topics", {})


def _topics(db, data, args):
    require(set(data) <= {"beside"})
    rows = _rows(db, args)
    if "beside" in data:
        require(isinstance(data["beside"], str))
        counts = {}
        for row in rows:
            if data["beside"] in row["tags"]:
                for tag in row["tags"]:
                    counts[tag] = counts.get(tag, 0) + 1
        return dict(count=counts.pop(data["beside"], 0), beside=_ranked(counts)[:12])
    counts, fresh, choices = {}, {}, _choices(db, args["me"])
    for row in rows:
        for tag in row["tags"]:
            counts[tag] = counts.get(tag, 0) + 1
            fresh[tag] = fresh.get(tag, 0) + (row["updated"] >= args["now"] - FRESH)
    kinds = choices.get("kinds", {})
    topics = [dict(topic, fresh=fresh[topic["name"]], kind=kinds.get(topic["name"], KINDS[0])) for topic in _ranked(counts)]
    return dict(topics=topics, alike=alike(topics, set(choices.get("apart", []))))


def _tag(value):
    continuity._validate_field_value("tags", [value])
    return value


def _retag(db, args, change):
    """Write other tags where `change` gives any. Returns the materials with the tags that they had."""
    earlier = []
    for row in db.execute("""SELECT kind,resource,version,fields FROM personal_state
                             WHERE member=:me AND kind!='preferences' AND json_array_length(fields,'$.tags')>0""", args).fetchall():
        fields = json.loads(row["fields"])
        tags = change(row["kind"], row["resource"], fields["tags"])
        if tags is None or tags == fields["tags"]:
            continue
        earlier.append(dict(kind=row["kind"], id=row["resource"], tags=fields["tags"]))
        db.execute("UPDATE personal_state SET version=version+1,confirmed_at=?,fields=? WHERE member=? AND kind=? AND resource=?",
                   (args["now"], json.dumps(dict(fields, tags=tags), ensure_ascii=False), args["me"], row["kind"], row["resource"]))
    return earlier


def _merged(tags, gone, into):
    return list(dict.fromkeys(into if tag == gone else tag for tag in tags))


def _merge(db, data, args):
    require(set(data) == {"gone", "into"} and data["gone"] != data["into"])
    gone, into = _tag(data["gone"]), _tag(data["into"])
    return dict(items=_retag(db, args, lambda kind, key, tags: _merged(tags, gone, into) if gone in tags else None))


def _restore(db, data, args):
    """Take a merge back. Whatever was tagged anew since then stays as it is."""
    require(set(data) == {"gone", "into", "items"} and type(data["items"]) is list and len(data["items"]) <= 20_000)
    gone, into, former = _tag(data["gone"]), _tag(data["into"]), {}
    for item in data["items"]:
        require(type(item) is dict and set(item) == {"kind", "id", "tags"} and isinstance(item["kind"], str) and isinstance(item["id"], str))
        continuity._validate_field_value("tags", item["tags"])
        former[item["kind"], item["id"]] = item["tags"]

    def change(kind, key, tags):
        before = former.get((kind, key))
        return before if before and tags == _merged(before, gone, into) else None
    return dict(restored=len(_retag(db, args, change)))


# ---- Paragraphs for a question

def _asked(db, data, args):
    """The question and the member's own materials. What others shared may not be sent to a model, nor may a report that quotes them."""
    require(set(data) <= {"question", "scope", "tag"})
    question, scope, tag = data.get("question"), data.get("scope", ""), data.get("tag", "")
    require(isinstance(question, str) and 0 < len(question) <= 4800 and scope in SCOPES and isinstance(tag, str) and len(tag) <= 64)
    rows = _rows(db, args, "owner=:me AND category NOT IN ('报告','简报')")
    if scope == "recent":
        rows = [row for row in rows if row["updated"] >= args["now"] - FRESH]
    if scope == "noted":
        rows = [row for row in rows if row["notes"] or row["remark"]]
    if tag:
        rows = [row for row in rows if tag in row["tags"]]
    quoting = {row["report"] for row in db.execute("SELECT report FROM report_access")}
    found, size = [], 0
    for row in rows[:SEARCHED]:
        if row["kind"] == "doc" and row["id"] in quoting:
            continue
        text = db.execute("SELECT body,'' summary FROM docs WHERE id=?" if row["kind"] == "doc" else
                          "SELECT transcript body,summary FROM jobs WHERE id=?", (row["id"],)).fetchone()
        size += len(text["body"] or "") + len(text["summary"] or "")
        if size > TEXT:
            break
        found.append(dict(_named(row), rev=row["rev"], body=text["body"] or "", text=text["summary"] or ""))
    return args["me"], question, found


# Two or three letters or digits, whatever stands beside them. Chinese needs no space around a name.
_SHORT = re.compile(r"(?<![a-z0-9])[a-z0-9]{2,3}(?![a-z0-9])")
_LITTLE = library._COMMON | frozenset("am an as at be by do go he if in is it me my no of oh ok on or so to up us we vs eg ie re ve ll".split())


def find(question, materials):
    """The materials and paragraphs that share the rarest words with the question."""
    asked = library._ADDRESS.sub(" ", question).casefold()
    # Short names such as AI, 5G and H1 matter here, unlike where two texts are compared.
    short = [word for word in dict.fromkeys(_SHORT.findall(asked)) if word not in _LITTLE and not word.isdigit()]
    terms = [*short, *(term for term in library._terms(asked) if library._EMPTY.sub("", term) and term not in short)][:60]
    # A question may consist of common words only.
    terms = terms or list(library._terms(asked))[:60] or [word for word in asked.split() if len(word) > 1][:20]
    latin = {term: re.compile(rf"(?<![a-z0-9]){re.escape(term)}(?![a-z0-9])" if term.isascii() else rf"(?<![^\W_]){re.escape(term)}(?![^\W_])") for term in terms if not library._is_chinese(term)}
    holds = lambda term, text: term in text and (term not in latin or latin[term].search(text) is not None)
    hits, known = [], dict.fromkeys(terms, 0)
    for row in materials:
        name, text = row["title"].casefold(), (row["body"] + "\n" + row["text"]).casefold()
        found = {term for term in terms if holds(term, name) or holds(term, text)}
        for term in found:
            known[term] += 1
        if found:
            hits.append((row, name, found))
    worth = {term: 1 / (1 + count) ** 0.5 for term, count in known.items()}
    score = lambda name, found: sum(worth[term] * (3 if holds(term, name) else 1) for term in found)
    ranked = sorted(((score(name, found), row, found) for row, name, found in hits), key=lambda entry: -entry[0])
    items, picked, size = [], 0, 0
    for value, row, found in ranked[:4 * FOUND]:
        if len(items) == FOUND or picked == PICKED or value < ranked[0][0] / 10:
            break
        parts = []
        for section, text in (("summary", row["text"]), ("body", row["body"])):
            for index, part in enumerate(reading.paragraphs(reading.normalized(text))):
                low = part.casefold()
                shared = [term for term in found if holds(term, low)]
                # Headings, pictures and the lines about the origin answer nothing.
                if shared and len(library._excerpt(part, 100)) >= 12 and len(part) <= 12_000 and "data:" not in low:
                    parts.append((sum(worth[term] for term in shared), section, index, part))
        chosen = []
        for _, section, index, part in sorted(parts, key=lambda entry: -entry[0])[:PARAGRAPHS]:
            if picked < PICKED and size + len(part) <= QUOTED:
                picked, size = picked + 1, size + len(part)
                chosen.append(dict(section=section, paragraph=index, text=part))
        if chosen:
            chosen.sort(key=lambda part: (part["section"] == "body", part["paragraph"]))
            items.append({name: row[name] for name in ("kind", "id", "rev", "title", "category", "source", "updated")} | dict(paragraphs=chosen))
    return dict(items=items)


def call(db, op, data, args):
    require(not args["guest"], 403, "read_only")
    return dict(look_back=_look_back, noted=_noted, topics=_topics, topic_merge=_merge, topic_restore=_restore, review_find=_asked)[op](db, data, args)
